// Support Tickets' page. The server script (server/main.luau) keeps the
// tickets; this page asks it for them and shows what it sends back.

/** @type {{ tickets: any[], isSupport: boolean, selected: any, replies: any[] }} */
const state = { tickets: [], isSupport: false, selected: null, replies: [] };

const $ = (id) => /** @type {HTMLElement} */ (document.getElementById(id));

/** Makes an element with text (never HTML: ticket text is other people's). */
function el(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function badge(text, open) {
  return el("span", text, open ? "badge open" : "badge");
}

function renderList() {
  const list = $("list");
  list.replaceChildren();
  if (state.tickets.length === 0) {
    list.append(el("li", "No tickets yet.", "muted"));
    return;
  }
  for (const ticket of state.tickets) {
    const item = el("li");
    item.setAttribute("role", "option");
    item.setAttribute("aria-selected", String(state.selected?.id === ticket.id));
    const top = el("div", undefined, "top");
    top.append(
      el("span", ticket.title),
      badge(ticket.state || "open", ticket.state !== "closed"),
    );
    item.append(
      top,
      el("div", `By ${ticket.author_name || "Unknown"} • ${ticket.priority || "normal"}`, "muted"),
    );
    item.addEventListener("click", () => {
      state.selected = ticket;
      state.replies = [];
      opencord.send("ticket.open", { id: ticket.id });
      render();
    });
    list.append(item);
  }
}

function renderDetail() {
  const detail = $("detail");
  detail.replaceChildren();
  const ticket = state.selected;
  document.body.classList.toggle("has-selection", ticket !== null);
  if (!ticket) {
    detail.append(el("p", "Select a ticket to view details.", "empty"));
    return;
  }

  const head = el("div", undefined, "row");
  const back = el("button", "Back", "back");
  back.type = "button";
  back.addEventListener("click", () => {
    state.selected = null;
    render();
  });
  const title = el("h2", ticket.title);
  title.style.flex = "1";
  title.style.margin = "0";
  head.append(back, title);
  if (state.isSupport && ticket.state !== "closed") {
    const close = el("button", "Close ticket", "danger");
    close.type = "button";
    close.addEventListener("click", () => opencord.send("ticket.close", { id: ticket.id }));
    head.append(close);
  }

  const meta = el("div", undefined, "row");
  meta.append(
    el("span", `By ${ticket.author_name || "Unknown"}`, "muted"),
    badge(ticket.state || "open", ticket.state !== "closed"),
    badge(ticket.priority || "normal", false),
  );

  const body = el("p", ticket.body);
  body.style.whiteSpace = "pre-wrap";

  const replies = el("div");
  for (const reply of state.replies) {
    const box = el("div", undefined, "reply");
    const text = el("div", reply.body);
    text.style.whiteSpace = "pre-wrap";
    box.append(el("strong", reply.author_name || "Unknown"), text);
    replies.append(box);
  }

  const form = el("form", undefined, "row");
  const input = document.createElement("input");
  input.placeholder = "Write a reply...";
  input.required = true;
  const send = el("button", "Reply", "primary");
  send.type = "submit";
  form.append(input, send);
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!input.value) return;
    opencord.send("ticket.reply", { id: ticket.id, body: input.value });
    input.value = "";
  });

  detail.append(head, meta, body, el("strong", `Replies (${state.replies.length})`), replies, form);
}

function render() {
  renderList();
  renderDetail();
}

function showError(message) {
  const box = $("error");
  box.textContent = message || "";
  box.hidden = !message;
}

// What the server sends.
opencord.on("hello", (viewer) => {
  $("viewer").textContent = viewer.name || "";
});

opencord.on("ticket.list", (data) => {
  state.tickets = data.tickets || [];
  if (data.is_support !== undefined) state.isSupport = data.is_support;
  render();
});

opencord.on("ticket.created", ({ ticket }) => {
  if (!state.tickets.some((t) => t.id === ticket.id)) state.tickets.unshift(ticket);
  render();
});

opencord.on("ticket.detail", (data) => {
  state.selected = data.ticket;
  state.replies = data.replies || [];
  render();
});

opencord.on("ticket.replied", (data) => {
  if (state.selected?.id === data.ticket_id) state.replies.push(data.reply);
  render();
});

opencord.on("ticket.closed", ({ ticket }) => {
  for (const t of state.tickets) if (t.id === ticket.id) t.state = "closed";
  if (state.selected?.id === ticket.id) state.selected.state = "closed";
  render();
});

opencord.on("ticket.error", (data) => showError(data.message));

// A new ticket, with an optional file attached.
const dialog = /** @type {HTMLDialogElement} */ ($("new-dialog"));
const fileInput = /** @type {HTMLInputElement} */ ($("new-file"));

$("new").addEventListener("click", () => dialog.showModal());
$("new-cancel").addEventListener("click", () => dialog.close());

$("new-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const title = /** @type {HTMLInputElement} */ ($("new-title"));
  const body = /** @type {HTMLTextAreaElement} */ ($("new-body"));
  const priority = /** @type {HTMLInputElement} */ (
    document.querySelector('input[name="priority"]:checked')
  );
  let text = body.value;
  const file = fileInput.files?.[0];
  if (file) {
    try {
      const stored = await opencord.upload(file, file.name);
      text += `\n\nAttached: ${stored.name} (${stored.size} bytes)`;
    } catch (error) {
      showError("The file wasn't uploaded: " + (error instanceof Error ? error.message : error));
      return;
    }
  }
  opencord.send("ticket.create", { title: title.value, body: text, priority: priority.value });
  title.value = body.value = fileInput.value = "";
  dialog.close();
});

render();
opencord.send("hello");
opencord.send("ticket.list");
