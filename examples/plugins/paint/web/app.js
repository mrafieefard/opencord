// Paint's page: one canvas filling the frame, the tools floating over it.
// Everyone draws on the same board, measured in units: its middle 1600 x
// 1000 is always in view, and a wider or taller frame shows more of it to
// draw on. Shapes keep their proportions at any size. Points from the
// pointer are turned back into board units before they're sent.

const BOARD_WIDTH = 1600;
const BOARD_HEIGHT = 1000;
// The server's limits: points per stroke (it takes x, y pairs) and strokes
// per board.
const MAX_POINTS = 100;
const MAX_STROKES = 300;
// How far past the middle's edges the server takes a point.
const REACH_X = 2 * BOARD_WIDTH;
const REACH_Y = 2 * BOARD_HEIGHT;

const COLORS = [
  { value: "text", label: "Ink" },
  { value: "#e03131", label: "Red" },
  { value: "#f59f00", label: "Yellow" },
  { value: "#2f9e44", label: "Green" },
  { value: "#1c7ed6", label: "Blue" },
];
const WIDTHS = [
  { value: 2, label: "Thin" },
  { value: 6, label: "Medium" },
  { value: 14, label: "Thick" },
];

const $ = (id) => /** @type {HTMLElement} */ (document.getElementById(id));
const canvas = /** @type {HTMLCanvasElement} */ ($("board"));
const context = /** @type {CanvasRenderingContext2D} */ (canvas.getContext("2d"));

/** @type {{id: string, color: string, width: number, points: number[]}[]} */
let strokes = [];
const ids = new Set();
let color = COLORS[0].value;
let width = WIDTHS[1].value;
/** Strokes being drawn now, by pointer id: board points so far. */
const inking = new Map();

/** Every stroke there is, the ones being drawn now among them. */
function allStrokes() {
  return [...strokes, ...[...inking.values()].map((s) => s.stroke)];
}

/**
 * The board's scale, and where its (0, 0) is on the canvas. The middle of
 * the board stays in the middle of the canvas, and the view takes in as much
 * around it as every stroke needs. Drawing inside your own view never
 * rescales it; only someone drawing further out than you can see does.
 */
function fit() {
  let halfWidth = BOARD_WIDTH / 2;
  let halfHeight = BOARD_HEIGHT / 2;
  for (const { points } of allStrokes()) {
    for (let i = 0; i < points.length; i += 2) {
      halfWidth = Math.max(halfWidth, Math.abs(points[i] - BOARD_WIDTH / 2));
      halfHeight = Math.max(halfHeight, Math.abs(points[i + 1] - BOARD_HEIGHT / 2));
    }
  }
  const scale = Math.min(canvas.clientWidth / (2 * halfWidth), canvas.clientHeight / (2 * halfHeight));
  return {
    scale,
    left: canvas.clientWidth / 2 - (BOARD_WIDTH / 2) * scale,
    top: canvas.clientHeight / 2 - (BOARD_HEIGHT / 2) * scale,
  };
}

function ink(value) {
  return value === "text"
    ? getComputedStyle(document.documentElement).getPropertyValue("--opencord-text").trim() || "#111"
    : value;
}

function draw() {
  const ratio = window.devicePixelRatio || 1;
  canvas.width = Math.round(canvas.clientWidth * ratio);
  canvas.height = Math.round(canvas.clientHeight * ratio);
  context.setTransform(ratio, 0, 0, ratio, 0, 0);
  const { scale, left, top } = fit();
  context.fillStyle =
    getComputedStyle(document.documentElement).getPropertyValue("--opencord-surface").trim() || "#f4f4f4";
  context.fillRect(0, 0, canvas.clientWidth, canvas.clientHeight);
  context.lineCap = context.lineJoin = "round";
  for (const stroke of allStrokes()) {
    context.strokeStyle = ink(stroke.color);
    context.lineWidth = stroke.width * scale;
    context.beginPath();
    for (let i = 0; i < stroke.points.length; i += 2) {
      const x = left + stroke.points[i] * scale;
      const y = top + stroke.points[i + 1] * scale;
      if (i === 0) context.moveTo(x, y);
      else context.lineTo(x, y);
    }
    // A tap is a dot.
    if (stroke.points.length === 2) context.lineTo(left + stroke.points[0] * scale + 0.01, top + stroke.points[1] * scale);
    context.stroke();
  }
}

/** Adds a stroke the board doesn't have yet, dropping the oldest past the server's limit. */
function add(stroke) {
  if (ids.has(stroke.id)) return;
  strokes.push(stroke);
  ids.add(stroke.id);
  if (strokes.length > MAX_STROKES) {
    const oldest = strokes.shift();
    if (oldest) ids.delete(oldest.id);
  }
}

/** At most MAX_POINTS of a stroke's points, evenly spread, keeping its first and last. */
function thin(points) {
  const count = points.length / 2;
  if (count <= MAX_POINTS) return points;
  const kept = [];
  for (let i = 0; i < MAX_POINTS; i++) {
    const at = Math.round((i * (count - 1)) / (MAX_POINTS - 1));
    kept.push(points[at * 2], points[at * 2 + 1]);
  }
  return kept;
}

function boardPoint(event) {
  const { scale, left, top } = fit();
  const rect = canvas.getBoundingClientRect();
  // A drag past the canvas's edge stays at the edge, and within what the
  // server takes.
  const clamp = (n, low, high) => Math.round(Math.min(high, Math.max(low, n)));
  const x = Math.min(canvas.clientWidth, Math.max(0, event.clientX - rect.left));
  const y = Math.min(canvas.clientHeight, Math.max(0, event.clientY - rect.top));
  return [
    clamp((x - left) / scale, -REACH_X, BOARD_WIDTH + REACH_X),
    clamp((y - top) / scale, -REACH_Y, BOARD_HEIGHT + REACH_Y),
  ];
}

canvas.addEventListener("pointerdown", (event) => {
  if (inking.size >= 10) return;
  canvas.setPointerCapture(event.pointerId);
  const id = crypto.randomUUID();
  inking.set(event.pointerId, { stroke: { id, color, width, points: boardPoint(event) } });
  draw();
});

canvas.addEventListener("pointermove", (event) => {
  const current = inking.get(event.pointerId);
  if (!current) return;
  current.stroke.points.push(...boardPoint(event));
  draw();
});

function finish(event) {
  const current = inking.get(event.pointerId);
  if (!current) return;
  inking.delete(event.pointerId);
  const stroke = { ...current.stroke, points: thin(current.stroke.points) };
  add(stroke);
  opencord.send("stroke", stroke);
  draw();
}
canvas.addEventListener("pointerup", finish);
canvas.addEventListener("pointercancel", (event) => {
  inking.delete(event.pointerId);
  draw();
});

// What the server sends.
opencord.on("stroke", (stroke) => {
  add(stroke);
  draw();
});

// The board so far, in parts, when the view opens.
opencord.on("strokes", (data) => {
  for (const stroke of data.strokes) add(stroke);
  draw();
});

opencord.on("clear", () => {
  strokes = [];
  ids.clear();
  draw();
});

// Who has the board open, from the server script.
let me = null;
let viewers = [];
function showViewers() {
  const others = viewers.filter((v) => v.id !== me?.id).length;
  $("line").textContent =
    others === 0 ? "Just you" : others === 1 ? "You and 1 other" : `You and ${others} others`;
}
opencord.on("hello", (viewer) => {
  me = viewer;
  showViewers();
});
opencord.on("viewers", (data) => {
  viewers = data.viewers;
  showViewers();
});

// The tools.
function choice(parent, items, selected, onChoose, className, role) {
  for (const item of items) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = className;
    button.setAttribute("role", role);
    button.title = item.label;
    button.setAttribute("aria-label", item.label);
    if (className === "swatch") button.style.background = item.value === "text" ? "var(--opencord-text)" : item.value;
    else button.textContent = item.label;
    button.addEventListener("click", () => {
      onChoose(item.value);
      for (const other of parent.children) other.setAttribute("aria-checked", String(other === button));
    });
    button.setAttribute("aria-checked", String(item.value === selected));
    parent.append(button);
  }
}
choice($("colors"), COLORS, color, (v) => (color = v), "swatch", "radio");
choice($("widths"), WIDTHS, width, (v) => (width = v), "", "radio");
$("clear").addEventListener("click", () => opencord.send("clear"));

new ResizeObserver(draw).observe(canvas);
draw();
opencord.send("hello");
opencord.send("board");
