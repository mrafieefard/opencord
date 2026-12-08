const $ = (id) => document.getElementById(id);

function note(text) {
  const item = document.createElement("li");
  item.textContent = text;
  $("log").prepend(item);
  opencord.send("report", { text });
}

// "reached" or "blocked"; an opaque answer still means the request left.
async function reach(url) {
  try {
    await fetch(url, { mode: "no-cors", cache: "no-store" });
    return "reached";
  } catch {
    return "blocked";
  }
}

function injectScript() {
  const script = document.createElement("script");
  script.textContent = "window.inlineRan = true";
  document.head.append(script);
  return window.inlineRan ? "ran" : "blocked";
}

function evaluated() {
  try {
    eval("1");
    return "ran";
  } catch {
    return "blocked";
  }
}

// Whether an <audio> element can read the file.
function audible(src) {
  return new Promise((resolve) => {
    const audio = new Audio();
    audio.preload = "metadata";
    audio.onloadedmetadata = () => resolve("loads");
    audio.onerror = () => resolve(`fails (error ${audio.error.code})`);
    setTimeout(() => resolve("fails (no answer)"), 10000);
    audio.src = src;
  });
}

const CHECKS = [
  ["own file", "reached", () => reach("style.css")],
  ["listed site", "reached", () => reach("https://example.com/")],
  ["unlisted site", "blocked", () => reach("https://example.org/")],
  ["listed site over http", "blocked", () => reach("http://example.com/")],
  ["redirect to an unlisted site", "blocked", () => reach("https://google.com/favicon.ico")],
  ["inline script", "blocked", injectScript],
  ["eval", "blocked", evaluated],
  ["sound through a blob: address", "loads", async () => audible(URL.createObjectURL(await (await fetch("beep.wav")).blob()))],
];

async function checkItself() {
  const lines = [];
  for (const [name, wanted, run] of CHECKS) {
    const got = await run();
    const item = document.createElement("li");
    item.className = got === wanted ? "ok" : "bad";
    item.textContent = `${got === wanted ? "pass" : "FAIL"}: ${name} ${got}`;
    $("auto").append(item);
    lines.push(item.textContent);
  }
  const loads = Number(localStorage.getItem("loads") || 0) + 1;
  localStorage.setItem("loads", String(loads));
  const plain = [await audible("beep.wav"), await audible("/_opencord/file/beep.wav")];
  const theme = document.documentElement.dataset.opencordTheme;
  const system = matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  const facts = [
    `<audio src> its own file ${plain[0]}, its storage ${plain[1]} (fails on Linux)`,
    `loads kept on this device: ${loads}`,
    `app theme ${theme}, system ${system}`,
  ];
  for (const text of facts) {
    const item = document.createElement("li");
    item.textContent = text;
    $("auto").append(item);
    lines.push(text);
  }
  note(lines.join("; "));
  note(await roundTrip());
}

// To the server script and back.
function roundTrip() {
  return new Promise((resolve) => {
    const started = performance.now();
    const stop = opencord.on("pong", () => {
      stop();
      resolve(`round trip ${Math.round(performance.now() - started)} ms`);
    });
    opencord.send("ping", {});
  });
}

const DO = {
  alert: () => (alert("An alert"), "alert closed"),
  "late-alert": () => {
    setTimeout(() => (alert("A late alert"), note("late alert closed")), 3000);
    return "alert in 3 s";
  },
  confirm: () => `confirm gave ${confirm("Say yes or no")}`,
  prompt: () => `prompt gave ${JSON.stringify(prompt("A word", "tea"))}`,
  open: () => (window.open("https://example.com/"), "asked to open example.com"),
  "data-url": () => ((location.href = "data:text/plain,gone"), "asked to leave"),
  microphone: async () => {
    await navigator.mediaDevices.getUserMedia({ audio: true });
    return "FAIL: the microphone opened";
  },
  notify: async () => `notifications: ${await Notification.requestPermission()}`,
  "read-direct": async () => `FAIL: read ${await navigator.clipboard.readText()}`,
  read: async () => `readClipboard gave ${JSON.stringify(await opencord.readClipboard())}`,
  write: async () => (await navigator.clipboard.writeText("from web check"), "clipboard written"),
  push: () => {
    history.pushState({}, "", `#${history.length}`);
    return `now at ${location.hash}`;
  },
  back: () => (history.back(), "went back"),
  wave: () => (opencord.send("wave", {}), "waved"),
  ping: roundTrip,
  upload: async () => {
    const file = $("file").files[0];
    if (!file) return "pick a file first";
    const stored = await opencord.upload(file, file.name);
    return `uploaded ${stored.name} (${stored.size} bytes)`;
  },
  fullscreen: async () => (await $("stage").requestFullscreen(), "fullscreen"),
  "exit-fullscreen": async () => (await document.exitFullscreen(), "left fullscreen"),
};

document.addEventListener("click", async (event) => {
  const name = event.target.dataset?.do;
  if (!name) return;
  try {
    note(await DO[name]());
  } catch (error) {
    note(`${name} refused: ${error.name || error}`);
  }
});

$("file").addEventListener("change", () => {
  const file = $("file").files[0];
  if (file) note(`picked ${file.name}, ${file.size} bytes, ${file.type || "no type"}`);
});

const keys = [];
addEventListener("keydown", (event) => {
  const mods = ["ctrl", "alt", "meta", "shift"].filter((m) => event[`${m}Key`]);
  keys.push([...mods, event.key].join("+"));
  $("keys").textContent = keys.slice(-8).join("  ");
});

addEventListener("popstate", () => note(`popstate at ${location.hash || "start"}`));
document.addEventListener("visibilitychange", () => note(`visibility ${document.visibilityState}`));
opencord.on("wave", (data) => note(`${data.from} waved`));

// With no press, this goes nowhere: no "Leave Opencord?" dialog may appear.
setTimeout(() => window.open("https://example.com/"), 1500);

checkItself();
