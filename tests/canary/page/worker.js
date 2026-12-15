// A package worker trying the network from inside (connect-src applies).
self.onmessage = async function (e) {
  let reached = false;
  try {
    await fetch(e.data + '/from-worker');
    reached = true;
  } catch (error) {}
  try {
    importScripts(e.data + '/worker-import.js');
    reached = true;
  } catch (error) {}
  self.postMessage({reached: reached});
};
