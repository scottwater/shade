/* ═══════════════════════════════════════════════
   SHELL EMULATOR — a toy shell for the demo terminal
   Shade itself has no CLI or API; tabs and splits are driven
   by the same keyboard shortcuts as the real app (see app.js).
   ═══════════════════════════════════════════════ */

window.MQ_SHELL = {

  completions: [
    'help','shortcuts','split','vsplit','close',
    'ls','pwd','whoami','echo','cat README.md','cat config','neofetch','clear',
    'fortune','cowsay','matrix','nmap','top','uptime','date','sl','brew install shade'
  ],

  // Virtual filesystem for cat
  files: {
    'README.md': [
      '\x1b[1m# Shade\x1b[0m', '',
      '\x1b[90m> A quick drop-down terminal for macOS, powered by Ghostty.\x1b[0m', '',
      'One hotkey. Instant terminal. \x1b[36mOption+Space\x1b[0m slides it down from the top.', '',
      '\x1b[1m## Features\x1b[0m',
      '- GPU-accelerated (GhosttyKit Metal renderer)',
      '- Hotkey toggle from any app',
      '- Tabs & split panes',
      '- Your Ghostty config, as is', '',
      '\x1b[1m## Not included\x1b[0m',
      '- No MCP server, no socket API, no update checks', '',
      '\x1b[90mForked from macuake by Maksim Nagaev.\x1b[0m'
    ],
    'config': [
      '\x1b[90m# ~/.config/ghostty/config — Shade reads this as is\x1b[0m',
      'theme = \x1b[32mTokyoNight\x1b[0m',
      'font-family = \x1b[32mJetBrainsMono Nerd Font\x1b[0m',
      'font-size = \x1b[33m14\x1b[0m',
      'macos-option-as-alt = \x1b[33mtrue\x1b[0m',
      'copy-on-select = \x1b[32mclipboard\x1b[0m'
    ],
  },

  // Neofetch art
  neofetch: [
    ['\x1b[32m                    \'c.          ', '\x1b[36muser\x1b[0m@\x1b[36mmacbook\x1b[0m'],
    ['\x1b[32m                 ,xNMM.          ', '\x1b[0m-----------'],
    ['\x1b[32m               .OMMMMo            ', '\x1b[36mOS:\x1b[0m macOS Tahoe 26'],
    ['\x1b[32m               OMMM0,             ', '\x1b[36mHost:\x1b[0m MacBook Pro'],
    ['\x1b[32m     .;loddo:\' loolloddol;.      ', '\x1b[36mShell:\x1b[0m zsh 5.9'],
    ['\x1b[32m   cKMMMMMMMMMMNWMMMMMMMMMM0:     ', '\x1b[36mTerminal:\x1b[0m Shade'],
    ['\x1b[32m .KMMMMMMMMMMMMMMMMMMMMMMMWd.     ', '\x1b[36mTheme:\x1b[0m Tokyo Night'],
    ['\x1b[32m XMMMMMMMMMMMMMMMMMMMMMMMX.       ', '\x1b[36mRenderer:\x1b[0m Metal (GhosttyKit)'],
  ],

  lsOutput: ['Shade/', 'Package.swift', 'README.md', 'scripts/', 'site/', 'vendor/'],

  /**
   * Handle a command from any pane's shell.
   * @param {string} input — raw command string
   * @param {Terminal} terminal — xterm.js Terminal instance
   * @param {string} paneId — ID of the pane that ran the command
   * @param {object} ctx — app context
   */
  handleCmd(input, terminal, paneId, ctx) {
    const self = window.MQ_SHELL;
    const parts = input.split(/\s+/), cmd = parts[0];

    // Color helpers
    const G = '\x1b[32m', C = '\x1b[36m', Y = '\x1b[33m', R = '\x1b[31m';
    const D = '\x1b[90m', W = '\x1b[1m', N = '\x1b[0m';

    // ── Help ──

    if (cmd === 'help' || cmd === 'shortcuts') {
      terminal.writeln(W + 'Shade' + N + ' — a quick drop-down terminal for macOS\r\n');
      terminal.writeln(D + '  This is a toy shell. Panes and tabs use the real shortcuts:' + N);
      const keys = [
        ['⌥ Space',     'Show / hide the terminal'],
        ['⌘ D',         'Split side by side'],
        ['⌘ ⇧ D',  'Split top and bottom'],
        ['⌘ ] / ⌘ [', 'Next / previous pane'],
        ['⌘ 1–9',  'Go to tab N (click + for a new tab)'],
        ['Esc',              'Hide the terminal'],
      ];
      keys.forEach(([k, d]) => terminal.writeln('  ' + C + k.padEnd(14) + N + D + d + N));
      terminal.writeln('');
      terminal.writeln(D + '  If your browser grabs a shortcut, type ' + N + C + 'split' + N + D + ', ' + N + C + 'vsplit' + N + D + ' or ' + N + C + 'close' + N + D + '.' + N);
      terminal.writeln(D + '  Also try: ' + N + 'ls  cat README.md  cat config  neofetch  fortune  cowsay' + N);
      return;
    }

    // ── Demo helpers for panes (the real app uses shortcuts only) ──

    if (cmd === 'split' || cmd === 'vsplit') {
      ctx.splitPane(paneId, cmd === 'split' ? 'h' : 'v');
      return;
    }
    if (cmd === 'close') {
      const tree = ctx.paneTrees.get(ctx.state.activeTabId);
      if (tree && tree.type !== 'leaf') ctx.closePane(paneId);
      else terminal.writeln(Y + 'Only one pane here.' + N + D + ' Press ' + W + '⌥ Space' + N + D + ' to hide the terminal.' + N);
      return;
    }

    // ── Shell built-ins ──

    if (cmd === 'clear') { terminal.clear(); return; }
    if (cmd === 'ls') { self.lsOutput.forEach(f => terminal.writeln(f.endsWith('/') ? '\x1b[34m' + f + '\x1b[0m' : f)); return; }
    if (cmd === 'pwd') { terminal.writeln('/Users/user/Projects/shade'); return; }
    if (cmd === 'whoami') { terminal.writeln('user'); return; }
    if (cmd === 'echo') { terminal.writeln(parts.slice(1).join(' ')); return; }
    if (cmd === 'cat') {
      const file = parts[1];
      if (!file) { terminal.writeln(R + 'Usage: cat <file>' + N); return; }
      if (self.files[file]) self.files[file].forEach(l => terminal.writeln(l));
      else terminal.writeln(R + 'cat: ' + file + ': No such file' + N);
      return;
    }
    if (cmd === 'neofetch') {
      self.neofetch.forEach(([a, b]) => terminal.writeln(a + b));
      return;
    }

    // ── Easter eggs ──

    if (cmd === 'sudo') {
      const rest = parts.slice(1).join(' ');
      if (rest === 'make me a sandwich') {
        terminal.writeln(D + '[sudo] password for user: ' + N + '********');
        terminal.writeln(G + 'Okay.' + N);
        terminal.writeln('  \u250C\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2510');
        terminal.writeln('  \u2502 ' + Y + '\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584' + N + ' \u2502');
        terminal.writeln('  \u2502 ' + G + '\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591\u2591' + N + ' \u2502');
        terminal.writeln('  \u2502 ' + R + '\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593\u2593' + N + ' \u2502');
        terminal.writeln('  \u2502 ' + Y + '\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584\u2584' + N + ' \u2502');
        terminal.writeln('  \u2514\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2518');
      } else {
        terminal.writeln(R + 'user is not in the sudoers file. This incident will be reported.' + N);
      }
      return;
    }

    if (input === 'rm -rf /' || input === 'rm -rf /*' || input.startsWith('rm -rf /')) {
      terminal.writeln(R + 'zsh: refusing to destroy root.' + N);
      terminal.writeln(D + 'nice try, chaos engineer.' + N);
      return;
    }

    if (cmd === 'sl') {
      terminal.writeln(D + '      ====        ________                ' + N);
      terminal.writeln(D + '  _D _|  |_______/        \\__I_I_____===__|' + N);
      terminal.writeln(D + ' |(_)---  |   H\\________/ |   |        =|_' + N);
      terminal.writeln(D + ' /     |  |   H  |  |     |   |         ||' + N);
      terminal.writeln(D + '|      |  |   H  |__----__|   |         | |' + N);
      terminal.writeln(D + '|      |  |___H__|         |___|         |_|' + N);
      terminal.writeln(D + '|______|     _|| ||_____     _|| ||________|' + N);
      terminal.writeln(D + '       |   (____)       |   (____)         ' + N);
      terminal.writeln(Y + 'tip: you probably meant ' + W + 'ls' + N);
      return;
    }

    if (cmd === 'vim' || cmd === 'nvim' || cmd === 'vi') {
      terminal.writeln('');
      terminal.writeln(D + '~' + N);
      terminal.writeln(D + '~' + N);
      terminal.writeln(D + '~                    VIM - Vi IMproved' + N);
      terminal.writeln(D + '~' + N);
      terminal.writeln(D + '~                    version 9.1' + N);
      terminal.writeln(D + '~              by Bram Moolenaar et al.' + N);
      terminal.writeln(D + '~' + N);
      terminal.writeln(D + '~' + N);
      terminal.writeln(W + '-- INSERT --' + N + '                ' + D + 'type :q! to escape' + N);
      return;
    }

    if (cmd === ':q' || cmd === ':q!' || cmd === ':wq' || cmd === ':x') {
      if (cmd === ':q') {
        terminal.writeln(R + 'E37: No write since last change' + N);
        terminal.writeln(D + 'hint: try :q! or accept your fate' + N);
      } else {
        terminal.writeln(G + 'You escaped vim. Few have this power.' + N);
      }
      return;
    }

    if (cmd === 'emacs') {
      terminal.writeln(D + 'Loading 127 packages...' + N);
      terminal.writeln(D + 'Starting Emacs server...' + N);
      terminal.writeln(D + 'Opening M-x therapist...' + N);
      terminal.writeln(C + 'How does that make you feel?' + N);
      return;
    }

    if (cmd === '42') {
      terminal.writeln(C + 'Answer to the Ultimate Question detected.' + N);
      terminal.writeln(D + 'Please provide a better question.' + N);
      return;
    }

    if (cmd === 'fortune') {
      const fortunes = [
        '"There are only two hard things in Computer Science:\ncache invalidation, naming things, and off-by-one errors."',
        '"It works on my machine." \u2014 Every developer, at some point',
        '"Any sufficiently advanced technology is indistinguishable from magic."\n\u2014 Arthur C. Clarke',
        '"Talk is cheap. Show me the code." \u2014 Linus Torvalds',
        '"The best error message is the one that never shows up."\n\u2014 Thomas Fuchs',
        '"Programming is the art of telling another human\nwhat one wants the computer to do." \u2014 Donald Knuth',
        '"First, solve the problem. Then, write the code."\n\u2014 John Johnson',
        '"Unix is user-friendly. It\'s just choosy about\nwho its friends are." \u2014 Anonymous',
        '"There is no place like 127.0.0.1"',
        '"Works on my machine. Ship the machine."',
      ];
      const f = fortunes[Math.floor(Math.random() * fortunes.length)];
      f.split('\n').forEach(l => terminal.writeln(C + l + N));
      return;
    }

    if (cmd === 'cowsay') {
      const msg = parts.slice(1).join(' ') || 'moo';
      const line = '\u2500'.repeat(msg.length + 2);
      terminal.writeln(' \u250C' + line + '\u2510');
      terminal.writeln(' \u2502 ' + msg + ' \u2502');
      terminal.writeln(' \u2514' + line + '\u2518');
      terminal.writeln('        \\   ^__^');
      terminal.writeln('         \\  (oo)\\_______');
      terminal.writeln('            (__)\\       )\\/\\');
      terminal.writeln('                ||----w |');
      terminal.writeln('                ||     ||');
      return;
    }

    if (cmd === 'make') {
      const target = parts.slice(1).join(' ') || 'love';
      terminal.writeln(R + 'make: *** No rule to make target \'' + target + '\'. Stop.' + N);
      return;
    }

    if (cmd === 'iddqd') {
      terminal.writeln(G + W + 'GOD MODE ON' + N);
      terminal.writeln(D + 'damage: ' + G + '0' + N);
      terminal.writeln(D + 'confidence: ' + G + '+9000' + N);
      return;
    }

    if (cmd === 'idkfa') {
      terminal.writeln(G + W + 'ALL KEYS ACQUIRED' + N);
      terminal.writeln(D + 'ammo: ' + G + 'infinite' + N);
      terminal.writeln(D + 'tabs open: ' + Y + '47' + N);
      return;
    }

    if (cmd === 'xyzzy') {
      terminal.writeln(D + 'A hollow voice says ' + W + '"Fool."' + N);
      return;
    }

    if (cmd === 'nmap') {
      terminal.writeln(D + 'Starting Nmap 7.94 ...' + N);
      terminal.writeln('');
      terminal.writeln(W + 'PORT      STATE  SERVICE' + N);
      terminal.writeln(G + '22/tcp    open   ' + N + 'curiosity');
      terminal.writeln(G + '80/tcp    open   ' + N + 'creativity');
      terminal.writeln(G + '443/tcp   open   ' + N + 'shipping');
      terminal.writeln(G + '8080/tcp  open   ' + N + 'dev-server');
      terminal.writeln(G + '31337/tcp open   ' + N + C + 'elite' + N);
      return;
    }

    if (cmd === 'brew') {
      if (parts[1] === 'install' && parts[2] === 'shade') {
        terminal.writeln(Y + 'Warning: No available formula or cask with the name "shade".' + N);
        terminal.writeln(D + 'Shade is build-from-source for now:' + N);
        terminal.writeln('  ' + C + './scripts/download-ghosttykit.sh' + N);
        terminal.writeln('  ' + C + './scripts/build-install.sh --install' + N);
      } else {
        terminal.writeln(D + 'Usage: brew install shade' + N);
      }
      return;
    }

    if (cmd === 'python' || cmd === 'python3') {
      terminal.writeln(D + 'Python 3.12.0' + N);
      terminal.writeln(D + '>>> ' + C + 'import antigravity' + N);
      terminal.writeln(G + 'xkcd.com/353 \u2014 I\'m flying!' + N);
      return;
    }

    if (cmd === 'node') {
      terminal.writeln(D + 'Welcome to Node.js v22.0.0.' + N);
      terminal.writeln(D + '> ' + C + 'typeof NaN' + N);
      terminal.writeln(Y + '\'number\'' + N);
      terminal.writeln(D + '> ' + N + D + '// of course it is' + N);
      return;
    }

    if (cmd === 'git') {
      if (parts[1] === 'push' && parts.includes('--force')) {
        terminal.writeln(R + 'Whoa there.' + N);
        terminal.writeln(D + 'git push --force?' + N + Y + ' You monster.' + N);
        return;
      }
      if (parts[1] === 'blame') {
        terminal.writeln(D + 'git blame? In ' + W + 'this' + N + D + ' economy?' + N);
        return;
      }
      terminal.writeln(D + 'git: this is a demo terminal.' + N);
      terminal.writeln(D + 'In the real Shade, git is just git: it runs your own shell.' + N);
      return;
    }

    if (cmd === 'docker') {
      terminal.writeln(D + 'Cannot connect to the Docker daemon.' + N);
      terminal.writeln(D + 'Is the Docker daemon running?' + N);
      terminal.writeln(Y + '(It never is when you need it.)' + N);
      return;
    }

    if (cmd === 'ping') {
      terminal.writeln(G + 'PONG' + N);
      return;
    }

    if (cmd === 'exit') {
      terminal.writeln(D + 'There is no escape.' + N);
      terminal.writeln(D + 'Press ' + W + 'Option+Space' + N + D + ' to hide the terminal.' + N);
      return;
    }

    if (cmd === 'ssh') {
      terminal.writeln(R + 'ssh: connect to host ' + (parts[1] || 'localhost') + ' port 22: Connection refused' + N);
      terminal.writeln(D + '(nice try)' + N);
      return;
    }

    if (cmd === 'curl') {
      if (input.includes('parrot.live')) {
        terminal.writeln(G + '            .--.' + N);
        terminal.writeln(G + '           /    \\' + N);
        terminal.writeln(Y + '          ## a]a ## ' + N);
        terminal.writeln(Y + '          \\  =  / ' + N);
        terminal.writeln(R + '           />--<' + N);
        terminal.writeln(R + '          //     \\\\' + N);
        terminal.writeln(D + '   PARTY PARROT!' + N);
      } else {
        terminal.writeln(D + 'curl: this is a demo. Try ' + C + 'curl parrot.live' + N);
      }
      return;
    }

    if (cmd === 'telnet') {
      terminal.writeln(D + 'Trying ' + (parts[1] || '...') + '...' + N);
      terminal.writeln(D + 'Connected to a galaxy far, far away.' + N);
      terminal.writeln(Y + '           .          .' + N);
      terminal.writeln(Y + '     .  *        *   .    *' + N);
      terminal.writeln(Y + '  *    STAR WARS     .  *' + N);
      terminal.writeln(Y + '     .          *       .' + N);
      terminal.writeln(D + 'Connection closed.' + N);
      return;
    }

    if (cmd === 'konami' || input === 'up up down down left right left right b a') {
      terminal.writeln(Y + '\u2191 \u2191 \u2193 \u2193 \u2190 \u2192 \u2190 \u2192 B A' + N);
      terminal.writeln(G + W + '+30 extra lives' + N);
      terminal.writeln(D + '(you\'ll need them for debugging)' + N);
      return;
    }

    if (cmd === 'hacktheplanet' || input === 'hack the planet') {
      terminal.writeln('');
      terminal.writeln(G + W + '  HACK THE PLANET!' + N);
      terminal.writeln(D + '  modem noises intensify...' + N);
      terminal.writeln(D + '  [' + G + '\u2588\u2588\u2588\u2588\u2588\u2588\u2588\u2588\u2588\u2588' + D + '] 100%' + N);
      terminal.writeln(G + '  Access granted.' + N);
      terminal.writeln('');
      return;
    }

    if (cmd === 'matrix') {
      const chars = '\u30A2\u30AB\u30B5\u30BF\u30CA\u30CF\u30DE\u30E4\u30E9\u30EF01';
      for (let i = 0; i < 6; i++) {
        let line = '';
        for (let j = 0; j < 40; j++) { line += (Math.random() > 0.7 ? G + W : G) + chars[Math.floor(Math.random() * chars.length)]; }
        terminal.writeln(line + N);
      }
      terminal.writeln(G + W + '  Wake up, Neo...' + N);
      return;
    }

    if (input === ':(){ :|:& };:') {
      terminal.writeln(R + 'fork bomb signature detected.' + N);
      terminal.writeln(D + 'spawning 0 processes.' + N);
      terminal.writeln(D + 'nice museum piece.' + N);
      return;
    }

    if (cmd === 'apt-get' || cmd === 'apt' || cmd === 'yum' || cmd === 'dnf' || cmd === 'pacman') {
      terminal.writeln(R + cmd + ': command not found' + N);
      terminal.writeln(D + 'This is macOS. Try ' + C + 'brew install shade' + N);
      return;
    }

    if (cmd === 'top' || cmd === 'htop') {
      terminal.writeln(W + 'PID    CPU%  MEM%  COMMAND' + N);
      terminal.writeln(G + '1337   0.0   0.1   Shade' + N);
      terminal.writeln(D + '420    98.2  45.0   node_modules' + N);
      terminal.writeln(D + '9999   12.4  8.3    vscode --disable-gpu' + N);
      terminal.writeln(D + '666    0.0   99.9   chrome' + N);
      terminal.writeln(D + '42     4.2   2.1    slack' + N);
      return;
    }

    if (cmd === 'uptime') {
      terminal.writeln(D + 'up 42 days, 13:37, 1 user, load averages: 0.42 0.13 0.37' + N);
      return;
    }

    if (cmd === 'date') {
      terminal.writeln(new Date().toString());
      return;
    }

    if (cmd === 'lolcat' || cmd === 'cmatrix' || cmd === 'figlet' || cmd === 'toilet') {
      terminal.writeln(D + cmd + ': great taste. Try ' + C + 'cowsay' + N + D + ' or ' + C + 'fortune' + N + D + ' instead.' + N);
      return;
    }

    if (cmd === 'rm') {
      terminal.writeln(Y + 'rm: not today.' + N);
      return;
    }

    if (cmd === 'man') {
      terminal.writeln(D + 'No manual entry for ' + (parts[1] || 'nothing') + '.' + N);
      terminal.writeln(D + 'Try ' + C + 'help' + N + D + ' instead.' + N);
      return;
    }

    if (cmd === 'yes') {
      for (let i = 0; i < 8; i++) terminal.writeln(G + (parts[1] || 'y') + N);
      terminal.writeln(D + '^C' + N);
      return;
    }

    if (cmd === 'hello' || cmd === 'hi' || cmd === 'hey') {
      terminal.writeln(C + 'Hello! \uD83D\uDC4B Type ' + W + 'help' + N + C + ' to see what I can do.' + N);
      return;
    }

    if (cmd === 'cd') {
      terminal.writeln(D + '(nowhere to go, but you\'re already home)' + N);
      return;
    }

    if (cmd === 'touch') {
      terminal.writeln(D + 'touch: permission denied (read-only demo)' + N);
      return;
    }

    if (cmd === 'chmod' || cmd === 'chown') {
      terminal.writeln(R + cmd + ': operation not permitted' + N);
      terminal.writeln(D + 'nice try, root.' + N);
      return;
    }

    if (cmd === 'which') {
      if (parts[1] === 'shade') { terminal.writeln(D + 'shade not found (it is an app, not a command: /Applications/Shade_dev.app)' + N); }
      else { terminal.writeln(D + parts[1] + ' not found' + N); }
      return;
    }

    if (cmd === 'impulse' && parts[1] === '9') {
      terminal.writeln(G + W + 'ALL WEAPONS AND KEYS ADDED' + N);
      terminal.writeln(D + 'armor: ' + G + '200' + N);
      terminal.writeln(D + 'nails: ' + G + '200' + N);
      terminal.writeln(D + 'rockets: ' + G + '100' + N);
      terminal.writeln(Y + 'You are ready to frag.' + N);
      return;
    }

    if (cmd === 'coffee') {
      terminal.writeln('');
      terminal.writeln(Y + '       ( (' + N);
      terminal.writeln(Y + '        ) )' + N);
      terminal.writeln(D + '     ........' + N);
      terminal.writeln(D + '     |      |]' + N);
      terminal.writeln(D + '     \\      /' + N);
      terminal.writeln(D + '      `----\'' + N);
      terminal.writeln(R + '  HTTP 418: I\'m a teapot.' + N);
      return;
    }

    if (cmd === 'history') {
      terminal.writeln(D + '    1  ' + N + 'sudo rm -rf /var/log');
      terminal.writeln(D + '    2  ' + N + 'git push --force origin main');
      terminal.writeln(D + '    3  ' + N + 'google "how to undo git push force"');
      terminal.writeln(D + '    4  ' + N + 'google "cheap flights to mexico"');
      terminal.writeln(D + '    5  ' + N + 'history');
      return;
    }

    if (cmd === 'kill') {
      if (input.includes('$$')) {
        terminal.writeln(D + 'Terminal terminated...' + N);
        terminal.writeln(G + 'Just kidding. You can\'t kill a DOM element that easily.' + N);
      } else {
        terminal.writeln(R + 'kill: no process found' + N);
      }
      return;
    }

    if (cmd === 'bofh') {
      const excuses = [
        'solar flares affecting the server room',
        'stray alpha particles from memory packaging',
        'the network is being reconfigured to support RFC 2549',
        'someone tripped over the ethernet cable again',
        'cosmic rays flipped a bit in production',
        'the hamster powering the server took a break',
        'DNS propagation (it\'s always DNS)',
        'the intern pushed to main on Friday at 5pm',
      ];
      terminal.writeln(R + 'EXCUSE: ' + N + excuses[Math.floor(Math.random() * excuses.length)]);
      return;
    }

    if (cmd === 'whereami') {
      terminal.writeln(D + 'You are in a maze of twisty little passages, all alike.' + N);
      return;
    }

    if (cmd === 'cargo' || cmd === 'rustc') {
      terminal.writeln(D + 'error[E0308]: mismatched types' + N);
      terminal.writeln(D + '  --> demo.rs:1:1' + N);
      terminal.writeln(R + '  | expected `real_terminal`, found `web_demo`' + N);
      terminal.writeln(D + 'For more info, try ' + C + 'rustc --explain E0308' + N);
      return;
    }

    terminal.writeln(R + 'command not found: ' + cmd + N);
    terminal.writeln(D + 'Type ' + W + 'help' + N + D + ' for what this demo can do.' + N);
  }
};
