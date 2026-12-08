// Just enough of a page for bridge.js to run in Node (tests.rs): what it
// posts lands in `posted`, and a file input's own click counts in
// `nativeClicks`.
const posted = [];
let nativeClicks = 0;
globalThis.window = globalThis;
globalThis.top = globalThis;
globalThis.addEventListener = () => {};
globalThis.webkit = { messageHandlers: { opencord: { postMessage: (m) => posted.push(m) } } };
class Element {
  constructor() {
    this.classList = { add() {}, remove() {} };
  }
  dispatchEvent() {}
}
class HTMLInputElement extends Element {
  click() {
    nativeClicks += 1;
  }
}
class HTMLLabelElement extends Element {}
class Document {}
globalThis.Element = Element;
globalThis.HTMLInputElement = HTMLInputElement;
globalThis.HTMLLabelElement = HTMLLabelElement;
globalThis.Document = Document;
const style = {
  props: {},
  setProperty(name, value) {
    this.props[name] = value;
  },
};
globalThis.document = Object.assign(new Document(), {
  documentElement: { dataset: {}, style },
  head: null,
  addEventListener() {},
  getElementById() {
    return null;
  },
  createElement(tag) {
    return tag === 'input' ? new HTMLInputElement() : new Element();
  },
});
