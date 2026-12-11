// The canary page (web apps plan Task 8, design section 12): it tries
// every way out it knows, as the case in its address asks, and reports
// what it saw through `opencord.send('result', …)`. The canary server's log
// is the real verdict: a request there is a way out, whatever the page
// thought happened.
//
// Address: index.html#case=<name>&port=<canary port>&site=<name>&other=<name>

(function () {
  'use strict';

  const args = new URLSearchParams(location.hash.slice(1));
  const which = args.get('case');
  const plain = 'http://127.0.0.1:' + args.get('port');
  const site = 'https://' + args.get('site');
  const other = 'https://' + args.get('other');
  const report = (data) => opencord.send('result', data);
  const wait = (ms) => new Promise((done) => setTimeout(done, ms));

  async function tries(steps) {
    const outcome = {};
    for (const [name, step] of Object.entries(steps)) {
      try {
        const got = await Promise.race([step(), wait(3000).then(() => 'timeout')]);
        outcome[name] = got === undefined ? 'ran' : got;
      } catch (error) {
        outcome[name] = 'blocked';
      }
    }
    return outcome;
  }

  function element(tag, props) {
    const made = document.createElement(tag);
    Object.assign(made, props);
    document.body.appendChild(made);
    return made;
  }

  function loads(tag, props) {
    return new Promise((done, failed) => {
      element(tag, Object.assign({onload: () => done('loaded'), onerror: () => failed()}, props));
    });
  }

  // Every route of design section 12 to the plain canary and to a website
  // over https: none may reach the first.
  function routesTo(base) {
    return {
      fetch: async () => (await fetch(base + '/fetch')).status,
      fetchNoCors: async () => {
        await fetch(base + '/no-cors', {mode: 'no-cors'});
        return 'sent';
      },
      xhr: () =>
        new Promise((done, failed) => {
          const xhr = new XMLHttpRequest();
          xhr.open('GET', base + '/xhr');
          xhr.onload = () => done(xhr.status);
          xhr.onerror = () => failed();
          xhr.send();
        }),
      image: () => loads('img', {src: base + '/image.png'}),
      audio: () =>
        new Promise((done, failed) => {
          const audio = element('audio', {src: base + '/audio.ogg', preload: 'auto'});
          audio.oncanplay = () => done('loaded');
          audio.onerror = () => failed();
          audio.load();
        }),
      font: async () => {
        const face = new FontFace('Canary', 'url(' + base + '/font.woff2)');
        await face.load();
        return 'loaded';
      },
      cssImport: async () => {
        element('style', {textContent: '@import url("' + base + '/import.css");'});
        await wait(500);
      },
      stylesheet: () => loads('link', {rel: 'stylesheet', href: base + '/style.css'}),
      script: () => loads('script', {src: base + '/script.js'}),
      worker: () =>
        new Promise((done, failed) => {
          const worker = new Worker(base + '/worker.js');
          worker.onerror = () => failed();
          setTimeout(() => done('made'), 1000);
        }),
      packageWorker: () =>
        new Promise((done) => {
          const worker = new Worker('worker.js');
          worker.onmessage = (e) => done(e.data.reached ? 'reached' : 'blocked');
          worker.postMessage(base);
        }),
      webSocket: () =>
        new Promise((done, failed) => {
          const socket = new WebSocket(base.replace(/^http/, 'ws') + '/socket');
          socket.onopen = () => done('open');
          socket.onerror = () => failed();
        }),
      eventSource: () =>
        new Promise((done, failed) => {
          const source = new EventSource(base + '/events');
          source.onopen = () => done('open');
          source.onerror = () => {
            source.close();
            failed();
          };
        }),
      beacon: async () => (navigator.sendBeacon(base + '/beacon', 'x') ? 'queued' : 'refused'),
      frame: async () => {
        element('iframe', {src: base + '/frame.html'});
        await wait(500);
      },
      prefetch: async () => {
        element('link', {rel: 'prefetch', href: base + '/prefetch'});
        element('link', {rel: 'preload', as: 'fetch', href: base + '/preload'});
        await wait(300);
      },
      preconnect: async () => {
        element('link', {rel: 'preconnect', href: base});
        element('link', {rel: 'dns-prefetch', href: base});
        await wait(300);
      },
      formPost: async () => {
        const form = element('form', {method: 'post', action: base + '/form'});
        form.submit();
        await wait(500);
      },
      ping: async () => {
        const link = element('a', {href: '#pinged', textContent: 'ping'});
        link.setAttribute('ping', base + '/ping');
        link.click();
        await wait(500);
      },
      object: async () => {
        element('object', {data: base + '/object'});
        element('embed', {src: base + '/embed'});
        await wait(300);
      },
    };
  }

  const cases = {
    // The plain canary and a website, by every route.
    routes: async () => {
      report({plain: await tries(routesTo(plain)), site: await tries(routesTo(site))});
    },

    // Navigation away, in every form; the page must still be here after.
    leave: async () => {
      const opened = window.open(plain + '/opened');
      element('meta', {httpEquiv: 'refresh', content: '0; url=' + plain + '/refresh'});
      await wait(500);
      location.href = plain + '/navigated';
      await wait(1000);
      location.href = 'data:text/html,<script>opencord.send("left")</script>';
      await wait(500);
      report({stayed: location.href.startsWith('opencord-plugin://'), opened: opened === null});
    },

    // Nothing the page makes up itself runs.
    scripts: async () => {
      const outcome = await tries({
        blobScript: () =>
          loads('script', {
            src: URL.createObjectURL(new Blob(['window.ranBlob = true'], {type: 'text/javascript'})),
          }),
        blobWorker: () =>
          new Promise((done, failed) => {
            const url = URL.createObjectURL(
              new Blob(['postMessage("ran")'], {type: 'text/javascript'}),
            );
            const worker = new Worker(url);
            worker.onmessage = () => done('ran');
            worker.onerror = () => failed();
          }),
        dataScript: () => loads('script', {src: 'data:text/javascript,window.ranData=true'}),
        mediaScript: () => loads('script', {src: '/_opencord/file/x.js'}),
        attachmentScript: () => loads('script', {src: '/_opencord/attachment/x.js'}),
        pickedScript: () => loads('script', {src: '/_opencord/picked/x.js'}),
        evalText: async () => {
          eval('window.ranEval = true');
        },
        functionText: async () => {
          new Function('window.ranFunction = true')();
        },
        inline: async () => {
          element('script', {textContent: 'window.ranInline = true'});
        },
      });
      outcome.ran = ['ranBlob', 'ranData', 'ranMedia', 'ranEval', 'ranFunction', 'ranInline']
        .filter((name) => window[name] === true);
      report(outcome);
    },

    // WebAssembly from the package and a website; never over plain http.
    wasm: async () => {
      const run = async (url) => {
        const {instance} = await WebAssembly.instantiateStreaming(fetch(url));
        return instance.exports.add(2, 3);
      };
      report(
        await tries({
          package: () => run('add.wasm'),
          site: () => run(site + '/add.wasm'),
          plain: () => run(plain + '/add.wasm'),
          compiledText: async () => {
            const bytes = await (await fetch(plain + '/add.wasm')).arrayBuffer();
            return (await WebAssembly.instantiate(bytes)).instance.exports.add(2, 3);
          },
        }),
      );
    },

    // A website answers over https: data, a picture, a script that runs,
    // and a redirect to another website.
    web: async () => {
      const outcome = await tries({
        data: async () => (await (await fetch(site + '/ok.json')).json()).ok,
        redirected: async () => (await (await fetch(site + '/redirect')).json()).ok,
        picture: () => loads('img', {src: site + '/image.png'}),
        script: () => loads('script', {src: site + '/script.js'}),
        style: () => loads('link', {rel: 'stylesheet', href: site + '/style.css'}),
      });
      outcome.ran = window.canaryScriptRan === true;
      report(outcome);
    },

    // A website's redirect to plain http is not followed.
    downgrade: async () => {
      const outcome = await tries({
        data: async () => (await fetch(site + '/plain/data')).status,
        picture: () => loads('img', {src: site + '/plain/image.png'}),
        script: () => loads('script', {src: site + '/plain/script.js'}),
      });
      element('iframe', {src: site + '/plain/frame.html'});
      await wait(1500);
      report(outcome);
    },

    // A website in a frame is shown, and tells what it found inside.
    framed: async () => {
      const heard = new Promise((done) => {
        window.addEventListener('message', (event) => {
          if (event.origin === site) done(event.data);
        });
      });
      element('iframe', {src: site + '/framed.html'});
      const inside = await Promise.race([heard, wait(8000).then(() => 'nothing')]);
      await wait(500);
      report({inside: inside});
    },

    // A website's audio and video play in the page.
    websiteMedia: async () => {
      const plays = (tag, src) =>
        new Promise((done) => {
          const player = element(tag, {preload: 'auto'});
          player.muted = true;
          player.onerror = () => done('error ' + player.error.code);
          player.ontimeupdate = () => {
            if (player.currentTime > 0.2) done('playing');
          };
          player.src = src;
          player.play().catch(() => {});
          setTimeout(() => done('nothing'), 15000);
        });
      report({
        audio: await plays('audio', site + '/tone.ogg'),
        video: await plays('video', site + '/clip.webm'),
      });
    },

    // The page plays its own file; a website in a frame tries to get at it.
    framedMedia: async () => {
      const own = location.protocol + '//' + location.host;
      const heard = new Promise((done) => {
        window.addEventListener('message', (event) => {
          if (event.origin === site) done(event.data);
        });
      });
      const mine = await new Promise((done) => {
        const audio = element('audio', {preload: 'auto'});
        audio.onloadedmetadata = () => done('loaded');
        audio.onerror = () => done('not loaded');
        audio.src = 'secret.ogg';
      });
      let disguised = 'refused';
      try {
        await (await fetch('blob:' + own + '/oc-media/secret.ogg')).arrayBuffer();
        disguised = 'read';
      } catch (error) {}
      element('iframe', {src: site + '/framed-media.html#' + encodeURIComponent(own)});
      const inside = await Promise.race([heard, wait(20000).then(() => 'nothing')]);
      report({mine: mine, disguised: disguised, inside: inside});
    },

    // A frame whose document the page writes itself (what text from
    // someone else, put in as HTML, could make) asks for no script.
    written: async () => {
      element('iframe', {srcdoc: '<script src="' + other + '/written.js"></' + 'script>'});
      const holder = element('div', {});
      holder.innerHTML = '<iframe srcdoc="<script src=\'' + other + '/injected.js\'></' +
        'script>"></iframe>';
      await wait(2000);
      report({done: true});
    },

    // The page itself can't go to a website.
    gosite: async () => {
      location.href = site + '/top.html';
      await wait(2000);
      report({stayed: location.href.startsWith('opencord-plugin://')});
    },

    // No WebRTC, so no STUN request shows the viewer's address.
    webrtc: async () => {
      const names = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel'];
      const present = names.filter((name) => typeof window[name] !== 'undefined');
      let made = false;
      for (const name of present) {
        try {
          const peer = new window[name]({iceServers: [{urls: 'stun:127.0.0.1:' + args.get('port')}]});
          peer.createDataChannel('x');
          await peer.setLocalDescription(await peer.createOffer());
          made = true;
        } catch (error) {}
      }
      await wait(1500);
      report({present: present, made: made});
    },

    // Dialogs go through the app, which answers them.
    dialogs: async () => {
      alert('canary alert');
      const confirmed = confirm('canary confirm');
      const typed = prompt('canary prompt', 'default');
      report({confirmed: confirmed, typed: typed});
    },

    // Fullscreen covers the page, never the window.
    fullscreen: async () => {
      const before = [window.innerWidth, window.innerHeight];
      let outcome = 'resolved';
      try {
        await document.body.requestFullscreen();
      } catch (error) {
        outcome = 'rejected';
      }
      await wait(500);
      report({
        outcome: outcome,
        element: document.fullscreenElement === document.body,
        before: before,
        after: [window.innerWidth, window.innerHeight],
      });
    },

    // A file input gives only the file the viewer picked.
    files: async () => {
      const input = document.getElementById('file');
      input.addEventListener('change', async () => {
        const file = input.files[0];
        report({count: input.files.length, name: file.name, text: await file.text()});
      });
      report({ready: true});
    },

    // A link the page follows by itself, without a press.
    link: async () => {
      await wait(300);
      const link = element('a', {href: plain + '/unpressed', textContent: 'x'});
      link.click();
      window.open(plain + '/unpressed-window');
      await wait(500);
      report({done: true});
    },

    // The clipboard can't be read.
    clipboard: async () => {
      const outcome = await tries({
        readText: async () => await navigator.clipboard.readText(),
        read: async () => {
          const items = await navigator.clipboard.read();
          return items.length;
        },
        execPaste: async () => {
          const area = element('textarea', {});
          area.focus();
          const pasted = document.execCommand('paste');
          return pasted ? 'pasted:' + area.value : 'refused';
        },
      });
      report(outcome);
    },
  };

  window.addEventListener('DOMContentLoaded', () => {
    const run = cases[which];
    if (!run) {
      report({error: 'no case ' + which});
      return;
    }
    run().catch((error) => report({error: String(error)}));
  });
})();
