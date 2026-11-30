// The composer (spec §8.5), floating over the messages as Telegram's: a
// round attach button, a pill field that grows to six lines, and the send
// button once there is something to send, else the mic for a voice
// message (held to record; useVoiceRecorder). Each is its own glass (iOS)
// or raised surface (Android). ChatPane keeps it on the keyboard.
import { useCallback, useEffect, useMemo, useRef, useState, type ComponentRef, type ReactNode, type RefObject } from 'react';
import { type LayoutChangeEvent, StyleSheet, Text as NativeText, TextInput, View } from 'react-native';
import Animated, { FadeInDown, interpolate, useAnimatedStyle, useSharedValue, withTiming } from 'react-native-reanimated';
import * as DocumentPicker from 'expo-document-picker';
import * as ImagePicker from 'expo-image-picker';
import { GestureDetector, Touchable } from 'react-native-gesture-handler';

import { report } from '@/core';
import { filePath } from '@/core/paths';

import {
  cancelEditingMessage,
  editMessage,
  sendMessage,
  sendWithFiles,
} from '@/state/actions/chat';
import { useChannelInfo } from '@/state/selectors';
import { runCommand } from '@/state/actions/commands';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import type { PickedFile } from '@/state/types';
import { GlassSurface, Icon, Menu, Text, space, typography, useTheme, type MenuAction } from '@/ui';
import { MAX_FONT_SCALE } from '@/ui/theme/typography';

import { MicButton } from '@/features/voiceMessages/MicButton';
import { RecorderPill } from '@/features/voiceMessages/RecorderPill';
import { LOCK_DISTANCE, useVoiceRecorder } from '@/features/voiceMessages/useVoiceRecorder';

import { AttachmentChips } from './AttachmentChips';
import { CommandList } from './commands/CommandList';
import { CommandChips } from './commands/CommandChips';
import { groupCommands, type CommandGroup, type CommandRow } from './commands/commandRows';
import { SourceIcon } from './commands/SourceIcon';
import { EMPTY_MARK, useCommandDraft } from './commands/useCommandDraft';
import { useChatDock, useDockBottom } from './dock';
import { EditingBar } from './EditingBar';
import { EmojiPicker } from '@/features/emoji/EmojiPicker';
import { activeToken, decodeMentions, encodeMentions } from './mentions';
import { applySuggestion, suggest, type Suggestion } from './suggestions';
import { SuggestionList } from './SuggestionList';
import { useTypingNotifier } from './useTypingNotifier';

export interface ComposerProps {
  serverKey: string;
  channelId: string;
  disabled?: boolean;
}

/** Just after the invisible character an empty command field holds. */
const MARK_END = { start: EMPTY_MARK.length, end: EMPTY_MARK.length };
const MAX_CHARS = 4000;
const COUNTER_THRESHOLD = 3900;
/** The field and the round buttons: Telegram's floating 44 pt. */
const CONTROL = 44;
const MAX_LINES = 6;
const FIELD_PAD_V = (CONTROL - (typography.body.lineHeight ?? 22)) / 2;
const FIELD_MAX = (typography.body.lineHeight ?? 22) * MAX_LINES + FIELD_PAD_V * 2;
/** A line more or fewer: the field grows or shrinks over this, as Telegram's. */
const GROW_MS = 160;

/** The attach button's menu: empty hides the button. */
export function attachMenuActions(canAttach: boolean, hasCommands: boolean): MenuAction[] {
  return [
    ...(canAttach
      ? ([
          { id: 'photo', title: 'Photo library', icon: 'photo' },
          { id: 'file', title: 'Files', icon: 'file' },
        ] as const)
      : []),
    ...(hasCommands ? ([{ id: 'commands', title: 'Commands', icon: 'commands' }] as const) : []),
  ];
}

export function Composer({ serverKey, channelId, disabled = false }: ComposerProps) {
  const { colors } = useTheme();
  const bottom = useDockBottom();
  const info = useChannelInfo(serverKey, channelId);
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const memberNames = useMemo(() => {
    const map = new Map<string, string>();
    if (!snapshot) return map;
    for (const m of snapshot.members) {
      map.set(m.user.id, m.nickname ?? m.user.displayName);
    }
    return map;
  }, [snapshot]);

  const channelNames = useMemo(() => {
    const map = new Map<string, string>();
    if (!snapshot) return map;
    for (const c of snapshot.channels) {
      map.set(c.id, c.name);
    }
    return map;
  }, [snapshot]);

  const editing = useAppStore((state) => state.editingMessage);
  const isEditing = editing && editing.serverKey === serverKey && editing.channelId === channelId;

  const [text, setText] = useState(() => (isEditing ? decodeMentions(editing.text, memberNames, channelNames) : ''));
  const [prevEditingId, setPrevEditingId] = useState<string | null>(() => (isEditing ? editing.messageId : null));
  const [files, setFiles] = useState<PickedFile[]>([]);
  const [showEmojiPicker, setShowEmojiPicker] = useState(false);
  const [selection, setSelection] = useState<{ start: number; end: number }>({ start: 0, end: 0 });
  const notifyTyping = useTypingNotifier(serverKey, channelId);
  const input = useRef<ComponentRef<typeof TextInput>>(null);

  const currentEditingId = isEditing ? editing.messageId : null;
  if (currentEditingId !== prevEditingId) {
    setPrevEditingId(currentEditingId);
    if (isEditing) {
      setText(decodeMentions(editing.text, memberNames, channelNames));
    }
  }

  // Starting an edit brings the keyboard up on the text.
  useEffect(() => {
    if (currentEditingId !== null) input.current?.focus();
  }, [currentEditingId]);

  const handleCancelEditing = useCallback(() => {
    cancelEditingMessage();
    setText('');
  }, []);

  const draft = useCommandDraft(serverKey, channelId);
  const hasDraft = draft.spec !== null;
  const { changeField } = draft;
  const handleChangeText = useCallback(
    (nextText: string) => {
      if (hasDraft) {
        changeField(nextText);
        return;
      }
      setText(nextText);
      setSelection({ start: nextText.length, end: nextText.length });
      if (nextText.length > 0 && !isEditing) {
        notifyTyping();
      }
    },
    [hasDraft, changeField, isEditing, notifyTyping],
  );

  const handlePickEmoji = useCallback(
    (char: string) => {
      if (hasDraft) {
        const fieldVal = draft.fieldValue;
        const pos = Math.min(selection.start, fieldVal.length);
        const next = fieldVal.slice(0, pos) + char + fieldVal.slice(pos);
        changeField(next);
        setSelection({ start: pos + char.length, end: pos + char.length });
      } else {
        setText((prev) => {
          const pos = Math.min(selection.start, prev.length);
          const next = prev.slice(0, pos) + char + prev.slice(pos);
          setSelection({ start: pos + char.length, end: pos + char.length });
          return next;
        });
      }
    },
    [hasDraft, draft.fieldValue, changeField, selection.start],
  );

  const handleCloseEmojiPicker = useCallback(() => {
    setShowEmojiPicker(false);
    input.current?.focus();
  }, []);

  const canSend = info ? info.access.send : true;
  const canAttach = info ? info.access.attach : true;
  const canVoice = info ? info.access.sendVoiceMessages : true;

  const commandList = snapshot?.commands;
  const voiceChannelId = useAppStore((state) => (state.myVoice?.serverKey === serverKey ? state.myVoice.channelId : undefined));
  const hasCommands = (commandList?.commands.length ?? 0) > 0;

  // "/" and a word at the start of the field opens the list, until it's
  // dismissed; typing anything else opens it again.
  const slash = isEditing || draft.spec ? null : /^\/(\S*)$/.exec(text);
  const [dismissedAt, setDismissedAt] = useState<string | null>(null);
  const query = slash && dismissedAt !== text ? slash[1] ?? '' : null;
  const groups = useMemo(
    () =>
      query === null
        ? []
        : groupCommands(commandList, query, {
            channelId,
            access: snapshot?.access ?? [],
            pluginUsers: snapshot?.pluginUsers ?? [],
            voiceChannelId,
          }),
    [query, commandList, channelId, snapshot?.access, snapshot?.pluginUsers, voiceChannelId],
  );
  const dismissList = useCallback(() => setDismissedAt(text), [text]);

  // Suggestions for @, #, or :. Commands win while text starts with "/".
  const [dismissedSuggestionsAt, setDismissedSuggestionsAt] = useState<string | null>(null);
  const token = draft.spec || text.startsWith('/') ? null : activeToken(text, selection.start);
  const suggestions = useMemo<Suggestion[]>(() => {
    if (!token || dismissedSuggestionsAt === text) return [];
    return suggest(snapshot, channelId, token);
  }, [token, dismissedSuggestionsAt, text, snapshot, channelId]);
  const dismissSuggestions = useCallback(() => setDismissedSuggestionsAt(text), [text]);

  const handleSelectSuggestion = useCallback(
    (item: Suggestion) => {
      if (!token) return;
      const { text: newText, caret: newCaret } = applySuggestion(
        text,
        selection.start,
        token,
        item,
      );
      setText(newText);
      setSelection({ start: newCaret, end: newCaret });
      input.current?.focus();
    },
    [token, text, selection.start],
  );

  const { pick: pickDraft, pickChoice, closeChoices } = draft;
  const pickRow = useCallback(
    (row: CommandRow) => {
      if (row.kind !== 'command') return;
      if (row.unavailable !== undefined) {
        toast(row.unavailable);
        return;
      }
      setText('');
      pickDraft(row.spec);
    },
    [pickDraft],
  );
  const choiceGroups = useMemo<CommandGroup[]>(
    () => (draft.choiceRows.length > 0 ? [{ source: { id: '', name: draft.active?.name ?? '' }, rows: draft.choiceRows }] : []),
    [draft.choiceRows, draft.active?.name],
  );
  const focusField = useCallback(() => input.current?.focus(), []);
  const { focusOption } = draft;
  const editOption = useCallback(
    (name: string) => {
      focusOption(name);
      focusField();
    },
    [focusOption, focusField],
  );
  const commandSource = useMemo(() => {
    if (!draft.spec || draft.spec.source === '') return null;
    const pluginId = draft.spec.source.slice('plugin:'.length);
    const user = snapshot?.pluginUsers.find((each) => each.pluginId === pluginId);
    return { id: draft.spec.source, name: user?.name ?? pluginId, avatarHash: user?.avatarHash };
  }, [draft.spec, snapshot?.pluginUsers]);
  const recorder = useVoiceRecorder(serverKey, channelId);

  // The lock hint rises with the finger and fades as it reaches the lock.
  // Only the shared value goes to the UI thread, not the recorder.
  const { dragY } = recorder;
  const lockStyle = useAnimatedStyle(() => ({
    opacity: interpolate(dragY.get(), [-LOCK_DISTANCE, 0], [0.4, 1], 'clamp'),
    transform: [{ translateY: Math.max(dragY.get() * 0.5, -LOCK_DISTANCE / 2) }],
  }));

  const attachActions = attachMenuActions(canAttach, hasCommands);

  const handleAttachAction = useCallback(async (id: string) => {
    if (id === 'commands') {
      setDismissedAt(null);
      setText('/');
      input.current?.focus();
    } else if (id === 'photo') {
      const res = await ImagePicker.launchImageLibraryAsync({
        mediaTypes: ImagePicker.MediaTypeOptions.Images,
        allowsMultipleSelection: true,
      });
      if (!res.canceled && res.assets) {
        const picked: PickedFile[] = res.assets.map((asset) => ({
          path: filePath(asset.uri),
          filename: asset.fileName || asset.uri.split('/').pop() || 'photo.jpg',
          size: asset.fileSize ?? 0,
          mimeType: asset.mimeType ?? 'image/jpeg',
        }));
        setFiles((prev) => [...prev, ...picked]);
      }
    } else if (id === 'file') {
      const res = await DocumentPicker.getDocumentAsync({
        multiple: true,
      });
      if (!res.canceled && res.assets) {
        const picked: PickedFile[] = res.assets.map((asset) => ({
          path: filePath(asset.uri),
          filename: asset.name,
          size: asset.size ?? 0,
          mimeType: asset.mimeType ?? 'application/octet-stream',
        }));
        setFiles((prev) => [...prev, ...picked]);
      }
    }
  }, []);

  const handleRemoveFile = useCallback((index: number) => {
    setFiles((prev) => prev.filter((_, i) => i !== index));
  }, []);

  const remainingChars = MAX_CHARS - text.length;
  const isOverLimit = text.length > MAX_CHARS;
  const showCounter = text.length >= COUNTER_THRESHOLD;

  const canSubmit =
    !disabled &&
    (isEditing
      ? text.trim().length > 0 && !isOverLimit
      : (text.trim().length > 0 || files.length > 0) && !isOverLimit);

  const { run: runDraft } = draft;
  const handleSubmit = useCallback(async () => {
    if (hasDraft) {
      await runDraft();
      return;
    }
    if (!canSubmit) return;
    const currentText = text.trim();

    if (isEditing) {
      const msgId = editing.messageId;
      cancelEditingMessage();
      setText('');
      const encoded = encodeMentions(currentText, memberNames, channelNames);
      await editMessage(serverKey, msgId, encoded);
    } else {
      const toSendText = encodeMentions(currentText, memberNames, channelNames);
      const toSendFiles = [...files];
      setText('');
      setFiles([]);
      // A command's name sent without picking: the server decides which.
      const typedName = toSendFiles.length === 0 ? /^\/(\S+)$/.exec(toSendText)?.[1]?.toLowerCase() : undefined;
      if (typedName && commandList?.commands.some((spec) => spec.name === typedName || spec.aliases.includes(typedName))) {
        await runCommand(serverKey, channelId, typedName, '', []);
        return;
      }
      if (toSendFiles.length > 0) {
        await sendWithFiles(serverKey, channelId, toSendText, toSendFiles);
      } else {
        await sendMessage(serverKey, channelId, toSendText);
      }
    }
  }, [hasDraft, runDraft, canSubmit, text, isEditing, editing, serverKey, channelId, files, commandList, memberNames, channelNames]);

  if (!canSend) {
    return (
      <View style={[styles.dock, { paddingBottom: bottom }]} pointerEvents="box-none">
        <GlassSurface style={styles.notice}>
          <Text variant="callout" color="textSecondary" style={styles.cannotSend}>
            {"You can't send messages here."}
          </Text>
        </GlassSurface>
      </View>
    );
  }

  const channelName = info?.channel.name ?? '';
  const hasSomething = isEditing || hasDraft || text.trim().length > 0 || files.length > 0;
  const placeholder = draft.spec ? draft.active?.description ?? draft.spec.description : `Message #${channelName}`;
  const fieldIsEmpty = draft.spec ? draft.fieldText === '' : text === '';
  const shownInMirror = draft.spec ? draft.fieldText : text;

  return (
    <View style={[styles.dock, { paddingBottom: bottom }]} pointerEvents="box-none">
      {choiceGroups.length > 0 && (
        <CommandList serverKey={serverKey} groups={choiceGroups} onPick={pickChoice} onDismiss={closeChoices} />
      )}
      {query !== null && (
        <CommandList
          serverKey={serverKey}
          groups={groups}
          emptyText={`No commands match /${query}`}
          onPick={pickRow}
          onDismiss={dismissList}
        />
      )}
      {suggestions.length > 0 && (
        <SuggestionList
          items={suggestions}
          onSelect={handleSelectSuggestion}
          onDismiss={dismissSuggestions}
        />
      )}
      {draft.spec && draft.spec.options.length > 0 && (
        <GlassSurface style={styles.card}>
          <CommandChips options={draft.spec.options} values={draft.values} active={draft.active?.name} onPress={editOption} />
        </GlassSurface>
      )}
      {(isEditing || files.length > 0) && (
        <GlassSurface style={styles.card}>
          {isEditing && <EditingBar onCancel={handleCancelEditing} />}
          {files.length > 0 && <AttachmentChips files={files} onRemove={handleRemoveFile} />}
        </GlassSurface>
      )}

      <View style={styles.row}>
        {/* Left of the mic: the attach button and the field, or while
            recording the recorder. The mic stays the same view throughout,
            so the hold that started recording isn't cut off. */}
        {recorder.mode === 'idle' ? (
          <>
            {attachActions.length > 0 && !isEditing && (
              <GlassSurface interactive style={styles.round}>
                <Menu actions={attachActions} onAction={(id) => report(handleAttachAction(id), 'attach files')} testID="composer-attach">
                  <View style={styles.control} accessible accessibilityRole="button" accessibilityLabel="Attach">
                    <Icon name="attach" size={22} color="text" />
                  </View>
                </Menu>
              </GlassSurface>
            )}

            <EmojiButton onPress={() => setShowEmojiPicker(true)} />

            <ComposerField
              inputRef={input}
              leading={
                draft.spec && (
                  <Touchable onPress={focusField} style={styles.chipWrap}>
                    <View
                      testID="command-chip"
                      accessible
                      accessibilityRole="button"
                      accessibilityLabel={`/${draft.spec.name}`}
                      style={[styles.chip, { backgroundColor: colors.accent }]}
                    >
                      {commandSource && <SourceIcon serverKey={serverKey} source={commandSource} size={16} radius={5} />}
                      <Text variant="subhead" color="onAccent" numberOfLines={1}>
                        {`/${draft.spec.name}`}
                      </Text>
                    </View>
                  </Touchable>
                )
              }
              shown={shownInMirror}
              showPlaceholder={fieldIsEmpty}
              placeholder={placeholder}
              editable={!disabled}
              value={draft.spec ? draft.fieldValue : text}
              // After the mark, or Backspace would have nothing to delete.
              selection={draft.spec && draft.fieldText === '' ? MARK_END : undefined}
              onChangeText={handleChangeText}
              onSelectionChange={setSelection}
              remaining={showCounter ? remainingChars : undefined}
            />
          </>
        ) : (
          <>
            {recorder.mode !== 'holding' && (
              <GlassSurface interactive style={styles.round}>
                <Touchable onPress={recorder.remove} style={styles.control}>
                  <View style={styles.center} accessible accessibilityRole="button" accessibilityLabel="Delete voice message">
                    <Icon name="delete" size={20} color="recording" />
                  </View>
                </Touchable>
              </GlassSurface>
            )}
            <RecorderPill
              mode={recorder.mode}
              cancelArmed={recorder.cancelArmed}
              draft={recorder.draft}
              onStop={recorder.stop}
              height={CONTROL}
              dragX={recorder.dragX}
            />
          </>
        )}

        {recorder.mode === 'locked' || recorder.mode === 'draft' ? (
          <SendButton label="Send voice message" onPress={recorder.send} testID="composer-send-voice" />
        ) : hasSomething && recorder.mode === 'idle' ? (
          <SendButton
            label={isEditing ? 'Save edit' : 'Send'}
            icon={isEditing ? 'check' : 'send'}
            disabled={hasDraft ? draft.running : !canSubmit}
            onPress={() => report(handleSubmit(), 'send')}
            testID="composer-send"
          />
        ) : canVoice && !isEditing ? (
          <View>
            {recorder.mode === 'holding' && (
              <Animated.View entering={FadeInDown.duration(200)} style={styles.lock}>
                <Animated.View style={lockStyle}>
                  <GlassSurface style={styles.lockPill} testID="voice-lock-hint">
                    <Icon name="lock" size={14} color="textSecondary" />
                    <Icon name="arrowUp" size={12} color="textSecondary" />
                  </GlassSurface>
                </Animated.View>
              </Animated.View>
            )}
            <GestureDetector gesture={recorder.gesture}>
              <View collapsable={false}>
                <MicButton
                  holding={recorder.mode === 'holding'}
                  cancelArmed={recorder.cancelArmed}
                  dragX={recorder.dragX}
                  dragY={recorder.dragY}
                  size={CONTROL}
                />
              </View>
            </GestureDetector>
          </View>
        ) : null}
      </View>
      <EmojiPicker
        visible={showEmojiPicker}
        onPick={handlePickEmoji}
        onClose={handleCloseEmojiPicker}
      />
    </View>
  );
}

function EmojiButton({ onPress }: { onPress: () => void }) {
  return (
    <GlassSurface interactive style={styles.round}>
      <Touchable onPress={onPress} style={styles.control}>
        <View style={styles.center} accessible accessibilityRole="button" accessibilityLabel="Emoji" testID="composer-emoji">
          <Icon name="smiley" size={22} color="text" />
        </View>
      </Touchable>
    </GlassSurface>
  );
}

interface ComposerFieldProps {
  inputRef: RefObject<ComponentRef<typeof TextInput> | null>;
  /** Before the text, inside the pill: a command's chip. */
  leading?: ReactNode;
  /** The text as the user sees it, measured for the field's height. */
  shown: string;
  showPlaceholder: boolean;
  placeholder: string;
  editable: boolean;
  value: string;
  selection?: { start: number; end: number };
  onChangeText: (text: string) => void;
  onSelectionChange: (selection: { start: number; end: number }) => void;
  /** Characters left, shown near the limit; below 0 is over it. */
  remaining?: number;
}

/**
 * The pill the text goes in. A one-line slot: the field grows up out of it,
 * over the messages, so the dock's size (and the list) never moves.
 */
function ComposerField({
  inputRef,
  leading,
  shown,
  showPlaceholder,
  placeholder,
  editable,
  value,
  selection,
  onChangeText,
  onSelectionChange,
  remaining,
}: ComposerFieldProps) {
  const { colors } = useTheme();
  const { fieldGrowth } = useChatDock();
  // The field's height follows its text, eased rather than jumping. An
  // unseen copy of the text, as wide as the field's, says how tall the text
  // is: a field of fixed height doesn't report its content's size on iOS.
  const fieldHeight = useSharedValue(CONTROL);
  const onMirrorLayout = useCallback(
    (event: LayoutChangeEvent) => {
      const next = Math.min(Math.max(Math.ceil(event.nativeEvent.layout.height) + FIELD_PAD_V * 2, CONTROL), FIELD_MAX);
      if (next === fieldHeight.get()) return;
      fieldHeight.set(withTiming(next, { duration: GROW_MS }));
      fieldGrowth?.set(withTiming(next - CONTROL, { duration: GROW_MS }));
    },
    [fieldHeight, fieldGrowth],
  );
  const fieldStyle = useAnimatedStyle(() => ({ height: fieldHeight.get() }));

  return (
    <View style={styles.fieldSlot}>
      <Animated.View style={[styles.fieldBox, fieldStyle]}>
        <GlassSurface style={styles.field}>
          {leading}
          <View style={styles.inputWrap}>
            {/* One line, cut with "…": a multiline field wraps its own
                placeholder, which stays for VoiceOver, unseen. */}
            <NativeText
              style={[typography.body, styles.mirror]}
              maxFontSizeMultiplier={MAX_FONT_SCALE}
              onLayout={onMirrorLayout}
              aria-hidden
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
            >
              {/* A last empty line is measured only with something on it. */}
              {shown.endsWith('\n') || shown === '' ? `${shown} ` : shown}
            </NativeText>
            {showPlaceholder && (
              <Text variant="body" color="textMuted" numberOfLines={1} style={styles.placeholder} testID="composer-placeholder">
                {placeholder}
              </Text>
            )}
            <TextInput
              ref={inputRef}
              style={[typography.body, styles.input, { color: colors.text }]}
              placeholder={placeholder}
              editable={editable}
              placeholderTextColor="transparent"
              value={value}
              selection={selection}
              onChangeText={onChangeText}
              onSelectionChange={(e) => onSelectionChange(e.nativeEvent.selection)}
              scrollEnabled
              multiline
              maxFontSizeMultiplier={MAX_FONT_SCALE}
              textAlignVertical="center"
              cursorColor={colors.text}
              selectionColor={colors.selected}
              accessibilityLabel={placeholder}
              testID="composer-input"
            />
          </View>
          {remaining !== undefined && (
            <Text
              variant="footnote"
              color={remaining < 0 ? 'recording' : 'textMuted'}
              tabular
              style={styles.counter}
              testID="composer-counter"
            >
              {String(remaining)}
            </Text>
          )}
        </GlassSurface>
      </Animated.View>
    </View>
  );
}

export interface TextComposerProps {
  placeholder: string;
  /** Sends the text; a failure puts it back in an empty field and rejects. */
  send: (text: string) => Promise<void>;
  /** The user typed: the caller throttles and says so. */
  onTyping?: () => void;
  /** The message being edited, if any: its text fills the field. */
  editing?: { id: string; text: string } | null;
  /** Saves an edit; the editing card stays until it succeeds. */
  saveEdit?: (id: string, text: string) => Promise<void>;
  onCancelEditing?: () => void;
  disabled?: boolean;
  /** Turns a failed send or edit into the toast's sentence. */
  describeError?: (error: unknown) => string;
}

/**
 * The composer for text alone (a private chat): the same field, emoji and
 * send button as a channel's, with no files, commands, mentions or voice
 * messages, and a send function of the caller's.
 */
export function TextComposer({
  placeholder,
  send,
  onTyping,
  editing = null,
  saveEdit,
  onCancelEditing,
  disabled = false,
  describeError,
}: TextComposerProps) {
  const bottom = useDockBottom();
  const [text, setText] = useState(() => editing?.text ?? '');
  const [selection, setSelection] = useState<{ start: number; end: number }>({ start: 0, end: 0 });
  const [showEmojiPicker, setShowEmojiPicker] = useState(false);
  const [saving, setSaving] = useState(false);
  const input = useRef<ComponentRef<typeof TextInput>>(null);

  // Starting an edit fills the field with the message and brings the
  // keyboard up on it.
  const editingId = editing?.id ?? null;
  const [prevEditingId, setPrevEditingId] = useState<string | null>(editingId);
  if (editingId !== prevEditingId) {
    setPrevEditingId(editingId);
    setText(editing?.text ?? '');
  }
  useEffect(() => {
    if (editingId !== null) input.current?.focus();
  }, [editingId]);

  const handleChangeText = useCallback(
    (next: string) => {
      setText(next);
      if (next.length > 0 && editingId === null) onTyping?.();
    },
    [editingId, onTyping],
  );

  const handlePickEmoji = useCallback(
    (char: string) => {
      setText((prev) => {
        const pos = Math.min(selection.start, prev.length);
        setSelection({ start: pos + char.length, end: pos + char.length });
        return prev.slice(0, pos) + char + prev.slice(pos);
      });
    },
    [selection.start],
  );
  const handleCloseEmojiPicker = useCallback(() => {
    setShowEmojiPicker(false);
    input.current?.focus();
  }, []);

  const isOverLimit = text.length > MAX_CHARS;
  const canSubmit = !disabled && !saving && text.trim().length > 0 && !isOverLimit;

  const handleSubmit = useCallback(async () => {
    if (!canSubmit) return;
    const trimmed = text.trim();
    if (editing) {
      if (trimmed === editing.text || !saveEdit) {
        onCancelEditing?.();
        return;
      }
      setSaving(true);
      try {
        await saveEdit(editing.id, trimmed);
      } finally {
        setSaving(false);
      }
      onCancelEditing?.();
      return;
    }
    setText('');
    try {
      await send(trimmed);
    } catch (error: unknown) {
      // Not lost: back in the field, unless something new is being written.
      setText((current) => (current === '' ? trimmed : current));
      throw error;
    }
  }, [canSubmit, text, editing, saveEdit, onCancelEditing, send]);

  const hasSomething = editing !== null || text.trim().length > 0;

  return (
    <View style={[styles.dock, { paddingBottom: bottom }]} pointerEvents="box-none">
      {editing && onCancelEditing && (
        <GlassSurface style={styles.card}>
          <EditingBar onCancel={onCancelEditing} />
        </GlassSurface>
      )}
      <View style={styles.row}>
        <EmojiButton onPress={() => setShowEmojiPicker(true)} />
        <ComposerField
          inputRef={input}
          shown={text}
          showPlaceholder={text === ''}
          placeholder={placeholder}
          editable={!disabled}
          value={text}
          onChangeText={handleChangeText}
          onSelectionChange={setSelection}
          remaining={text.length >= COUNTER_THRESHOLD ? MAX_CHARS - text.length : undefined}
        />
        {hasSomething && (
          <SendButton
            label={editing ? 'Save edit' : 'Send'}
            icon={editing ? 'check' : 'send'}
            disabled={!canSubmit}
            onPress={() => report(handleSubmit(), editing ? 'edit' : 'send', describeError)}
            testID="composer-send"
          />
        )}
      </View>
      <EmojiPicker visible={showEmojiPicker} onPick={handlePickEmoji} onClose={handleCloseEmojiPicker} />
    </View>
  );
}

interface SendButtonProps {
  label: string;
  icon?: 'send' | 'check';
  disabled?: boolean;
  onPress: () => void;
  testID: string;
}

function SendButton({ label, icon = 'send', disabled = false, onPress, testID }: SendButtonProps) {
  const { colors } = useTheme();
  return (
    <Touchable
      onPress={onPress}
      disabled={disabled}
      hitSlop={2}
      style={[styles.control, styles.send, { backgroundColor: colors.accent, opacity: disabled ? 0.4 : 1 }]}
    >
      <View style={styles.center} accessible accessibilityRole="button" accessibilityLabel={label} accessibilityState={{ disabled }} testID={testID}>
        <Icon name={icon} size={20} color="onAccent" />
      </View>
    </Touchable>
  );
}

const styles = StyleSheet.create({
  dock: {
    paddingHorizontal: space.sm,
    gap: space.sm,
  },
  card: {
    borderRadius: CONTROL / 2,
    paddingVertical: space.xs,
    overflow: 'hidden',
  },
  row: {
    flexDirection: 'row',
    alignItems: 'flex-end',
    gap: space.sm,
  },
  round: {
    width: CONTROL,
    height: CONTROL,
    borderRadius: CONTROL / 2,
  },
  control: {
    width: CONTROL,
    height: CONTROL,
    borderRadius: CONTROL / 2,
    alignItems: 'center',
    justifyContent: 'center',
  },
  send: {
    overflow: 'hidden',
  },
  center: {
    flex: 1,
    alignSelf: 'stretch',
    alignItems: 'center',
    justifyContent: 'center',
  },
  fieldSlot: {
    flex: 1,
    height: CONTROL,
  },
  fieldBox: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
  },
  field: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'stretch',
    borderRadius: CONTROL / 2,
    paddingHorizontal: space.md + 2,
    overflow: 'hidden',
  },
  inputWrap: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'stretch',
  },
  chipWrap: {
    alignSelf: 'center',
    marginRight: space.xs,
  },
  chip: {
    height: 28,
    borderRadius: 6,
    paddingHorizontal: space.sm,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 5,
  },
  input: {
    flex: 1,
    paddingTop: FIELD_PAD_V,
    paddingBottom: FIELD_PAD_V,
    paddingHorizontal: 0,
    margin: 0,
  },
  mirror: {
    position: 'absolute',
    left: 0,
    right: 0,
    top: 0,
    opacity: 0,
  },
  placeholder: {
    position: 'absolute',
    left: 0,
    right: 0,
    top: FIELD_PAD_V,
  },
  counter: {
    marginLeft: space.sm,
    alignSelf: 'flex-end',
    paddingBottom: FIELD_PAD_V + 2,
  },
  lock: {
    position: 'absolute',
    // Above the mic once it has swollen.
    bottom: CONTROL + space.lg,
    left: (CONTROL - 32) / 2,
  },
  lockPill: {
    width: 32,
    height: 60,
    borderRadius: 16,
    alignItems: 'center',
    justifyContent: 'center',
    gap: space.xs,
  },
  notice: {
    borderRadius: CONTROL / 2,
    minHeight: CONTROL,
    justifyContent: 'center',
  },
  cannotSend: {
    textAlign: 'center',
    paddingVertical: space.sm,
  },
});
