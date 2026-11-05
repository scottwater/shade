/* ═══════════════════════════════════════════════
   SCROLL DEMO SCRIPT
   Each step: { cmd, out[], onComplete?(ctx), onRevert?(ctx), promptChar?, skipPrompt? }
   onComplete fires when step scrolls into view.
   onRevert fires when scrolling back past the step.
   A quick hit: check something, split, run a server, close it, hide.
   ═══════════════════════════════════════════════ */

let mqCloseTimer = null;

window.MQ_DEMO = [
  // 1. A quick check
  {
    cmd: "git status",
    out: [
      '<span class="qt-out">On branch main</span>',
      '<span class="qt-out">Your branch is up to date with \'origin/main\'.</span>',
      '<span class="qt-ok">nothing to commit, working tree clean</span>',
      '',
    ]
  },

  // 2. Split the pane
  {
    cmd: '',
    skipPrompt: true,
    out: [
      '<span class="qt-key">⌘D</span> <span class="qt-note">split the pane</span>',
    ],
    onComplete: (ctx) => { ctx.showDemoSplit(); },
    onRevert: (ctx) => { ctx.hideDemoSplit(); }
  },

  // 3. Dev server on the right
  {
    cmd: '',
    skipPrompt: true,
    out: [
      '<span class="qt-note">start a dev server on the right</span>',
      '',
    ],
    onComplete: (ctx) => { ctx.fillDemoSplit(); },
    onRevert: (ctx) => { ctx.unfillDemoSplit(); }
  },

  // 4. Poke it from the left
  {
    cmd: "curl -s localhost:8080 | head -1",
    out: [
      '<span class="qt-out">&lt;!DOCTYPE HTML&gt;</span>',
      '',
    ]
  },

  // 5. Stop the server and close the pane
  {
    cmd: '',
    skipPrompt: true,
    out: [
      '<span class="qt-key">⌃C</span> <span class="qt-key">⌘W</span> <span class="qt-note">stop the server, close the pane</span>',
      '',
    ],
    onComplete: (ctx) => {
      ctx.killDemoSplit();
      mqCloseTimer = setTimeout(() => ctx.hideDemoSplit(), 400);
    },
    onRevert: (ctx) => {
      clearTimeout(mqCloseTimer);
      ctx.showDemoSplit();
      ctx.fillDemoSplit();
    }
  },

  // 6. Gone
  {
    cmd: '',
    skipPrompt: true,
    out: [
      '<span class="qt-key">⌥Space</span> <span class="qt-note">and it’s gone. Back to what you were doing.</span>'
    ]
  }
];
