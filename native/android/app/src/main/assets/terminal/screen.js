'use strict';
(() => {
  const view = document.getElementById('terminal');
  const terminal = new Terminal({ cols:80, rows:24, fontSize:13, fontFamily:'monospace',
    scrollback:1500, cursorBlink:true, allowProposedApi:false, screenReaderMode:true,
    theme:{background:'#101216', foreground:'#eceef3'} });
  terminal.open(view);
  const bridge=window.D1vTerm;
  terminal.onData(s => bridge.input(s));
  // No link, clipboard, filesystem or network APIs are exposed to terminal output.
  const size = () => {
    const screen=view.querySelector('.xterm-screen'); if (!screen) return;
    const rect=screen.getBoundingClientRect(), charWidth=rect.width/terminal.cols, charHeight=rect.height/terminal.rows;
    if (!(charWidth>0 && charHeight>0)) return;
    const cols=Math.max(2,Math.min(1000,Math.floor((view.clientWidth-3)/charWidth)));
    const rows=Math.max(1,Math.min(500,Math.floor(view.clientHeight/charHeight)));
    if (cols !== terminal.cols || rows !== terminal.rows) terminal.resize(cols,rows);
    bridge.resize(cols,rows);
  };
  let timer;
  window.addEventListener('resize',() => {clearTimeout(timer); timer=setTimeout(size,80);});
  window.d1vOutput=(b64) => terminal.write(Uint8Array.from(atob(b64),c=>c.charCodeAt(0)));
  window.d1vReset=() => terminal.reset();
  bridge.ready();
  requestAnimationFrame(size);
})();
