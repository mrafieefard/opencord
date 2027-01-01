//! The voice nodes this server sends people to, and which node serves which
//! channel (Phase 2 plan §3.4). Everyone in a channel is on the same node;
//! a channel keeps its node until it is empty.

use std::collections::{HashMap, HashSet};
use std::sync::{Mutex, MutexGuard, PoisonError};

use opencord_common::address::Fingerprint;
use opencord_voice::bridge::MusicBridge;
use opencord_voice::node::{NodeCommand, VoiceNode};

/// Which node serves a channel. Ordered so the embedded node comes first.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum NodeId {
    Embedded,
    External(String),
}

/// How clients reach a node.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NodeLink {
    /// `wss://` URL; empty for the embedded node, at this server's `/voice`.
    pub endpoint: String,
    pub fingerprint: Fingerprint,
    /// The node runs an audio bridge at its endpoint (Phase 3 plan §13.1).
    pub music: bool,
}

/// Where a channel's music goes in (Phase 3 plan §13.1).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MusicTarget {
    /// This server's own bridge.
    Embedded,
    /// An external node's bridge, at `host:port`; `None` when the node
    /// runs none.
    External { id: String, bridge: Option<String> },
}

/// `host:port` of a `wss://host:port` endpoint.
pub fn authority(endpoint: &str) -> String {
    endpoint
        .trim_start_matches("wss://")
        .split('/')
        .next()
        .unwrap_or_default()
        .to_owned()
}

/// Sends commands to an external node over its control channel.
pub trait CommandSink: Send + Sync + std::fmt::Debug {
    fn send(&self, command: NodeCommand);
}

/// One control channel's hold on an external node. A node that registers
/// again replaces it; the old one then no longer counts for anything.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Registration {
    id: String,
    generation: u64,
}

impl Registration {
    pub fn id(&self) -> &str {
        &self.id
    }
}

#[derive(Debug)]
struct External {
    generation: u64,
    link: NodeLink,
    sink: Box<dyn CommandSink>,
    participants: u32,
}

/// The voice node this server runs itself, and the audio bridge beside it.
#[derive(Debug, Clone)]
pub struct Embedded {
    pub node: VoiceNode,
    pub bridge: Option<MusicBridge>,
    /// Which installation this is: every node installed gets a new one.
    pub generation: u64,
}

#[derive(Debug, Default)]
struct Inner {
    /// Under the same lock as the assignments, so no channel is assigned
    /// to a node being removed.
    embedded: Option<Embedded>,
    external: HashMap<String, External>,
    assignments: HashMap<i64, NodeId>,
    /// Channels whose node went away and whose people haven't all been
    /// told where to go next. Someone joining one meanwhile gives it a
    /// node, so having a node doesn't mean everyone there knows it:
    /// only [`VoiceNodes::settle`] takes a channel out.
    unplaced: HashSet<i64>,
    next_generation: u64,
    embedded_generations: u64,
}

impl Inner {
    fn current(&self, registration: &Registration) -> Option<&External> {
        self.external
            .get(&registration.id)
            .filter(|node| node.generation == registration.generation)
    }

    /// Unassigns the channels of `id`, returning them.
    fn take_channels(&mut self, id: &str) -> Vec<i64> {
        let lost: Vec<i64> = self
            .assignments
            .iter()
            .filter(|(_, node)| matches!(node, NodeId::External(node) if node == id))
            .map(|(channel, _)| *channel)
            .collect();
        for channel in &lost {
            self.assignments.remove(channel);
            self.unplaced.insert(*channel);
        }
        lost
    }

    /// Unassigns the embedded node's channels, returning them.
    fn take_embedded_channels(&mut self) -> Vec<i64> {
        let lost: Vec<i64> = self
            .assignments
            .iter()
            .filter(|(_, node)| **node == NodeId::Embedded)
            .map(|(channel, _)| *channel)
            .collect();
        for channel in &lost {
            self.assignments.remove(channel);
            self.unplaced.insert(*channel);
        }
        lost
    }

    fn channels_on(&self, id: &NodeId) -> usize {
        self.assignments.values().filter(|node| *node == id).count()
    }
}

pub struct VoiceNodes {
    /// This server's own certificate, which the embedded node is behind.
    fingerprint: Fingerprint,
    inner: Mutex<Inner>,
}

impl std::fmt::Debug for VoiceNodes {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VoiceNodes")
            .field("embedded", &self.lock().embedded.is_some())
            .finish_non_exhaustive()
    }
}

impl VoiceNodes {
    /// Without an embedded node: see [`Self::install_embedded`].
    pub fn new(fingerprint: Fingerprint) -> Self {
        Self {
            fingerprint,
            inner: Mutex::new(Inner::default()),
        }
    }

    /// The node this server runs itself, if it runs one now.
    pub fn embedded(&self) -> Option<VoiceNode> {
        self.lock()
            .embedded
            .as_ref()
            .map(|embedded| embedded.node.clone())
    }

    /// The audio bridge beside the embedded node, if music is on.
    pub fn music_bridge(&self) -> Option<MusicBridge> {
        self.lock()
            .embedded
            .as_ref()
            .and_then(|embedded| embedded.bridge.clone())
    }

    /// Which installation the embedded node now is, if there is one.
    pub fn embedded_generation(&self) -> Option<u64> {
        self.lock()
            .embedded
            .as_ref()
            .map(|embedded| embedded.generation)
    }

    /// Makes `node` the embedded node, with its bridge; returns its
    /// generation, new for every node installed. Remove the one before
    /// first: any still installed is replaced without being stopped.
    pub fn install_embedded(&self, node: VoiceNode, bridge: Option<MusicBridge>) -> u64 {
        let mut inner = self.lock();
        debug_assert!(
            inner.embedded.is_none(),
            "the embedded node was not removed"
        );
        inner.embedded_generations += 1;
        let generation = inner.embedded_generations;
        inner.embedded = Some(Embedded {
            node,
            bridge,
            generation,
        });
        generation
    }

    /// Takes the node and its channels out in one step. The channels have
    /// no node now; the caller stops the node.
    pub fn remove_embedded(&self) -> Option<(Embedded, Vec<i64>)> {
        let mut inner = self.lock();
        let embedded = inner.embedded.take()?;
        Some((embedded, inner.take_embedded_channels()))
    }

    /// How many external nodes are registered now.
    pub fn external_online(&self) -> usize {
        self.lock().external.len()
    }

    /// The node serving `channel_id`, picking one if the channel has none:
    /// the node with the fewest people, then the fewest channels; ties go
    /// to the embedded node.
    pub fn link_for(&self, channel_id: i64) -> Option<NodeLink> {
        let mut inner = self.lock();
        let id = self.assign(&mut inner, channel_id)?;
        match id {
            NodeId::Embedded => Some(NodeLink {
                endpoint: String::new(),
                fingerprint: self.fingerprint,
                music: true,
            }),
            NodeId::External(id) => inner.external.get(&id).map(|node| node.link.clone()),
        }
    }

    /// The node serving `channel_id`, picked now if it has none.
    fn assign(&self, inner: &mut Inner, channel_id: i64) -> Option<NodeId> {
        Some(match inner.assignments.get(&channel_id).cloned() {
            Some(id) => id,
            None => {
                let embedded = inner
                    .embedded
                    .as_ref()
                    .map(|embedded| (embedded.node.load().participants, NodeId::Embedded));
                let external = inner
                    .external
                    .iter()
                    .map(|(id, node)| (node.participants, NodeId::External(id.clone())));
                let (_, _, id) = embedded
                    .into_iter()
                    .chain(external)
                    .map(|(participants, id)| (participants, inner.channels_on(&id), id))
                    .min()?;
                inner.assignments.insert(channel_id, id.clone());
                id
            }
        })
    }

    /// Where `channel_id`'s music goes in: the bridge where its node runs;
    /// `None` while the channel has no node. Never picks one: only placing
    /// the channel's people does, so that they are told where it is
    /// (`voice::place_unassigned`). Music asks for every frame, and may
    /// ask between a node going away and that placing.
    pub fn music_target(&self, channel_id: i64) -> Option<MusicTarget> {
        let inner = self.lock();
        Some(match inner.assignments.get(&channel_id).cloned()? {
            NodeId::Embedded => MusicTarget::Embedded,
            NodeId::External(id) => {
                let bridge = inner
                    .external
                    .get(&id)
                    .filter(|node| node.link.music)
                    .map(|node| authority(&node.link.endpoint));
                MusicTarget::External { id, bridge }
            }
        })
    }

    /// The node serving `channel_id`, if any.
    pub fn node_of(&self, channel_id: i64) -> Option<NodeId> {
        self.lock().assignments.get(&channel_id).cloned()
    }

    /// External nodes' bridges, as `host:port`.
    pub fn music_bridges(&self) -> Vec<String> {
        let mut bridges: Vec<String> = self
            .lock()
            .external
            .values()
            .filter(|node| node.link.music)
            .map(|node| authority(&node.link.endpoint))
            .collect();
        bridges.sort();
        bridges
    }

    /// Sends a command to the node serving `channel_id`, if any.
    pub fn send(&self, channel_id: i64, command: NodeCommand) {
        let inner = self.lock();
        match inner.assignments.get(&channel_id) {
            Some(NodeId::Embedded) => {
                if let Some(embedded) = &inner.embedded {
                    embedded.node.send(command);
                }
            }
            Some(NodeId::External(id)) => {
                if let Some(node) = inner.external.get(id) {
                    node.sink.send(command);
                }
            }
            None => {}
        }
    }

    /// The channel is empty: its next participant may get another node.
    pub fn release(&self, channel_id: i64) {
        let mut inner = self.lock();
        inner.assignments.remove(&channel_id);
        inner.unplaced.remove(&channel_id);
    }

    /// Channels served now.
    pub fn assigned(&self) -> Vec<i64> {
        self.lock().assignments.keys().copied().collect()
    }

    /// For placing people: the channels that have a node, and the
    /// channels whose node went away since their people were last placed,
    /// even if someone joining gave them a node meanwhile. People in a
    /// channel of the first set that isn't in the second know their node.
    pub fn to_place(&self) -> (HashSet<i64>, HashSet<i64>) {
        let inner = self.lock();
        let assigned = inner.assignments.keys().copied().collect();
        (assigned, inner.unplaced.clone())
    }

    /// The people of `placed` were told where their channel is now. A
    /// channel that has no node (it got none, or lost it again since)
    /// stays to place, unless nobody is `waiting` in it any more.
    pub fn settle(&self, placed: &[i64], waiting: &HashSet<i64>) {
        let Inner {
            unplaced,
            assignments,
            ..
        } = &mut *self.lock();
        unplaced.retain(|channel| {
            waiting.contains(channel)
                && !(placed.contains(channel) && assignments.contains_key(channel))
        });
    }

    /// An external node is available. If it was registered already, the old
    /// registration ends and its channels have no node now: the node starts
    /// again without any.
    pub fn register(&self, id: &str, link: NodeLink, sink: Box<dyn CommandSink>) -> Registration {
        let mut inner = self.lock();
        inner.take_channels(id);
        inner.next_generation += 1;
        let generation = inner.next_generation;
        inner.external.insert(
            id.to_owned(),
            External {
                generation,
                link,
                sink,
                participants: 0,
            },
        );
        Registration {
            id: id.to_owned(),
            generation,
        }
    }

    pub fn report_load(&self, registration: &Registration, participants: u32) {
        let mut inner = self.lock();
        if let Some(node) = inner
            .external
            .get_mut(&registration.id)
            .filter(|node| node.generation == registration.generation)
        {
            node.participants = participants;
        }
    }

    /// Whether the registered node serves `channel_id`.
    pub fn serves(&self, registration: &Registration, channel_id: i64) -> bool {
        let inner = self.lock();
        inner.current(registration).is_some()
            && inner.assignments.get(&channel_id)
                == Some(&NodeId::External(registration.id.clone()))
    }

    /// An external node is gone: returns the channels it served, which have
    /// no node now. Nothing happens if it registered again since.
    pub fn unregister(&self, registration: &Registration) -> Vec<i64> {
        let mut inner = self.lock();
        if inner.current(registration).is_none() {
            return Vec::new();
        }
        inner.external.remove(&registration.id);
        inner.take_channels(&registration.id)
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::time::Duration;

    use ed25519_dalek::SigningKey;
    use opencord_voice::node::NodeConfig;

    use super::*;

    #[derive(Debug, Default)]
    struct Recorder(Arc<Mutex<Vec<NodeCommand>>>);

    impl CommandSink for Recorder {
        fn send(&self, command: NodeCommand) {
            self.0.lock().unwrap().push(command);
        }
    }

    fn link(name: &str) -> NodeLink {
        NodeLink {
            music: false,
            endpoint: format!("wss://{name}.example:7712"),
            fingerprint: [1; 32],
        }
    }

    fn register(nodes: &VoiceNodes, name: &str) -> Registration {
        nodes.register(name, link(name), Box::new(Recorder::default()))
    }

    #[test]
    fn without_any_node_a_channel_gets_none() {
        let nodes = VoiceNodes::new([0; 32]);

        assert_eq!(nodes.link_for(5), None);
        assert!(nodes.assigned().is_empty());
    }

    #[test]
    fn channels_go_to_the_least_loaded_node_and_stay_until_released() {
        let nodes = VoiceNodes::new([0; 32]);
        let a = register(&nodes, "a");
        let b = register(&nodes, "b");
        nodes.report_load(&a, 10);
        nodes.report_load(&b, 3);

        let first = nodes.link_for(5).unwrap();
        nodes.report_load(&b, 50);
        let again = nodes.link_for(5).unwrap();
        nodes.release(5);
        let after_release = nodes.link_for(5).unwrap();

        assert_eq!(first, link("b"));
        assert_eq!(again, link("b"), "a channel keeps its node");
        assert_eq!(after_release, link("a"));
    }

    #[test]
    fn equally_loaded_nodes_take_turns() {
        let nodes = VoiceNodes::new([0; 32]);
        register(&nodes, "a");
        register(&nodes, "b");

        let picks = [nodes.link_for(1), nodes.link_for(2), nodes.link_for(3)];

        assert_eq!(picks, [Some(link("a")), Some(link("b")), Some(link("a"))]);
    }

    #[tokio::test]
    async fn the_embedded_node_competes_on_load_too() {
        let key = SigningKey::from_bytes(&[3; 32]);
        let (embedded, _events) = VoiceNode::start(NodeConfig {
            udp_port: 0,
            public_address: None,
            verifying_key: Some(key.verifying_key()),
            heartbeat_interval: Duration::from_secs(5),
        })
        .await
        .unwrap();
        let nodes = VoiceNodes::new([0; 32]);
        nodes.install_embedded(embedded, None);
        let a = register(&nodes, "a");

        let first = nodes.link_for(1).unwrap();
        let second = nodes.link_for(2).unwrap();
        nodes.report_load(&a, 4);
        let third = nodes.link_for(3).unwrap();

        assert_eq!(first.endpoint, "", "ties go to the embedded node");
        assert_eq!(second, link("a"));
        assert_eq!(third.endpoint, "");
    }

    #[test]
    fn a_lost_node_gives_back_its_channels() {
        let nodes = VoiceNodes::new([0; 32]);
        let commands = Arc::new(Mutex::new(Vec::new()));
        let a = nodes.register("a", link("a"), Box::new(Recorder(Arc::clone(&commands))));
        nodes.link_for(5);
        nodes.link_for(6);
        nodes.send(
            5,
            NodeCommand::Disconnect {
                user_id: 1,
                channel_id: 5,
            },
        );

        let mut lost = nodes.unregister(&a);
        lost.sort();

        assert_eq!(lost, [5, 6]);
        assert_eq!(commands.lock().unwrap().len(), 1);
        assert_eq!(nodes.link_for(5), None);
    }

    #[test]
    fn a_node_registering_again_starts_without_channels() {
        let nodes = VoiceNodes::new([0; 32]);
        let old = register(&nodes, "a");
        nodes.link_for(5);

        let new = register(&nodes, "a");
        let assigned_after = nodes.assigned();
        let lost_by_old = nodes.unregister(&old);

        assert!(assigned_after.is_empty());
        assert!(
            lost_by_old.is_empty(),
            "the old registration is already gone"
        );
        assert_eq!(nodes.link_for(5), Some(link("a")));
        assert!(nodes.serves(&new, 5));
    }

    #[test]
    fn a_node_serves_only_its_own_channels() {
        let nodes = VoiceNodes::new([0; 32]);
        let a = register(&nodes, "a");
        nodes.link_for(5);
        let b = register(&nodes, "b");
        nodes.link_for(6);

        assert!(nodes.serves(&a, 5));
        assert!(!nodes.serves(&a, 6));
        assert!(nodes.serves(&b, 6));
        assert!(!nodes.serves(&b, 7));
    }

    async fn start_node() -> VoiceNode {
        let (node, _events) = VoiceNode::start(NodeConfig {
            udp_port: 0,
            public_address: None,
            verifying_key: None,
            heartbeat_interval: Duration::from_secs(5),
        })
        .await
        .unwrap();
        node
    }

    #[tokio::test]
    async fn removing_the_embedded_node_frees_its_channels() {
        let nodes = VoiceNodes::new([0; 32]);
        nodes.install_embedded(start_node().await, None);
        register(&nodes, "a");
        // Ties go to the embedded node: 1 and 3 on it, 2 on a.
        nodes.link_for(1);
        nodes.link_for(2);
        nodes.link_for(3);

        let (removed, mut freed) = nodes.remove_embedded().unwrap();
        removed.node.stop().await;
        freed.sort_unstable();

        assert_eq!(freed, [1, 3]);
        assert_eq!(nodes.assigned(), [2]);
        assert_eq!(nodes.node_of(1), None);
        assert_eq!(nodes.link_for(1), Some(link("a")));
        assert!(nodes.embedded().is_none());
        assert!(nodes.remove_embedded().is_none());
    }

    #[tokio::test]
    async fn each_embedded_node_has_its_own_generation() {
        let nodes = VoiceNodes::new([0; 32]);
        assert_eq!(nodes.embedded_generation(), None);

        let first = nodes.install_embedded(start_node().await, None);
        let seen = nodes.embedded_generation();
        let (removed, _) = nodes.remove_embedded().unwrap();
        removed.node.stop().await;
        let second = nodes.install_embedded(start_node().await, None);

        assert_eq!(first, 1);
        assert_eq!(seen, Some(first));
        assert_eq!(removed.generation, first);
        assert_ne!(second, first);
        assert_eq!(nodes.embedded_generation(), Some(second));
    }
}
