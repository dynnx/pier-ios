import Foundation

/// Saying the line back (shadowing) and answering a dictation by voice. Subling's own page records through the
/// browser, which has no microphone in here, so the app records, listens and plays (SublingVoice). Runs after
/// Subling's scripts and puts its own steps in place of theirs; the vendored files stay as they are.
enum SublingSpeakScript {
    static let source = #"""
(function (g) {
  'use strict';
  const SL = g.SL;
  const H = g.webkit && g.webkit.messageHandlers && g.webkit.messageHandlers.harbor;
  const P = SL && SL.Player && SL.Player.prototype;
  if (!P || !H || g.__slSpeak) return;
  const ask = (what, data) => H.postMessage(Object.assign({ op: 'voice', do: what }, data || {})).catch(() => null);
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);

  // ---------------------------------------------------------------- dictation: "Say it"
  /** As much of the browser's SpeechRecognition as Subling uses. */
  class Speech {
    async start() {
      const on = await ask('mic');
      if (this.over) return;
      if (!on || !on.ok) return this.fail(on);
      await ask('take', { ms: 15000, quiet: true });
      if (this.over) return;
      const said = await ask('words', { lang: this.lang });
      if (this.over) return;
      if (!said || said.error) return this.fail(said);
      if (said.text) this.onresult && this.onresult({ results: [Object.assign([{ transcript: said.text }], { isFinal: true })] });
      else SL.toast('Nothing was heard');
      this.end();
    }
    fail(answer) {
      if (answer && answer.error) SL.toast(answer.error, 'error');
      this.end();
    }
    end() {
      this.over = true;
      this.onend && this.onend();
    }
    stop() {
      ask('enough');
    }
    abort() {
      this.over = true;
      ask('hush');
    }
  }
  const speechCtor = P.speechCtor;
  P.speechCtor = function () {
    return speechCtor.call(this) || Speech;
  };

  // ---------------------------------------------------------------- shadowing
  P.shadowTurn = async function () {
    const d = this.shadow;
    if (!d) return;
    const ms = Math.round(Math.max(1800, Math.min(15000, (d.end - d.start) * 1300 + 900)));
    d.phase = 'turn';
    d.tries++;
    const on = await ask('mic');
    if (this.shadow !== d || d.phase !== 'turn') return;
    const ok = !!(on && on.ok);
    if (!ok && on && on.error && !d.noMic) SL.toast(on.error, 'error');
    d.noMic = !ok;
    d.said = null;
    showSaid(this);
    this.shadowStatus(ok ? 'Your turn: say it the same way' : 'Your turn: say it aloud', ok);
    const meter = this.dictEl.querySelector('.shm');
    if (meter) {
      meter.hidden = false;
      const bar = meter.querySelector('i');
      bar.style.transition = 'none';
      bar.style.width = '0%';
      void bar.offsetWidth;
      bar.style.transition = `width ${ms}ms linear`;
      bar.style.width = '100%';
    }
    const turn = d.tries;
    if (ok) await ask('take', { ms });
    else await new Promise((r) => (d.timer = setTimeout(r, ms)));
    if (this.shadow !== d || d.phase !== 'turn' || d.tries !== turn) return;
    if (meter) meter.hidden = true;
    d.url = ok ? 'take' : null;
    if (ok) {
      const p = this.primary();
      const lang = (p && p.lang) || SL.S.targetLang;
      ask('words', { lang }).then((said) => {
        if (this.shadow !== d || d.tries !== turn || !said) return;
        d.said = said.error ? { error: said.error } : this.dictCompare(this.cueText(d.cue).replace(/\s*\n\s*/g, ' '), said.text || '', lang);
        showSaid(this);
      });
    }
    this.shadowDone();
  };

  /** How much of the line was understood, word by word. */
  function showSaid(player) {
    const d = player.shadow;
    const st = player.dictEl.querySelector('.shst');
    if (!d || !st) return;
    let el = player.dictEl.querySelector('.dres');
    if (!el) {
      el = document.createElement('div');
      el.className = 'dres';
      st.after(el);
    }
    const r = d.said;
    if (!r) return void (el.innerHTML = '');
    if (r.error) return void (el.innerHTML = `<div class="dscore">${esc(r.error)}</div>`);
    // Accents can't be heard apart from the word, so "near" is right here.
    const right = r.ok + r.near;
    const all = right === r.total;
    const words = r.parts.filter((x) => x.st !== 'extra').map((x) => `<span class="dw ${x.st === 'near' ? 'ok' : x.st}">${esc(x.t)}</span>`).join(' ');
    el.innerHTML = `<div class="dline">${words}</div><div class="dscore${all ? ' good' : ''}">${all ? 'Every word was clear' : `${right} of ${r.total} words were clear`}</div>`;
  }

  P.shadowPlayMine = async function (then) {
    const d = this.shadow;
    if (!d || !d.url) return;
    this.video.pause();
    const turn = (d.play = (d.play || 0) + 1);
    await ask('mine');
    if (this.shadow !== d || d.play !== turn) return;
    if (then) then();
    else this.shadowStatus('Once more, or the next line');
  };

  const halt = P.shadowHalt;
  P.shadowHalt = function () {
    const d = this.shadow;
    if (d) {
      d.play = (d.play || 0) + 1;
      // A take that is being made is thrown away; a finished one can still be played.
      ask(d.phase === 'turn' ? 'hush' : 'quiet');
    }
    return halt.call(this);
  };
  const stopShadow = P.stopShadow;
  P.stopShadow = function () {
    const had = this.shadow;
    stopShadow.call(this);
    if (had) ask('hush');
  };

  /** No keyboard shortcuts on a phone. */
  const status = P.shadowStatus;
  P.shadowStatus = function (text, live) {
    return status.call(this, text.replace(' (Enter)', ''), live);
  };
  function addSheet() {
    const root = SL.hostEl && SL.hostEl() && SL.root();
    if (!root) return void setTimeout(addSheet, 300);
    const el = document.createElement('style');
    el.textContent = '.sl-dict .dhint{display:none}.sl-dict .db{min-height:40px}.sl-dict .dbar{flex-wrap:wrap}';
    root.appendChild(el);
  }
  addSheet();
  g.__slSpeak = true;
})(typeof globalThis !== 'undefined' ? globalThis : self);
"""#
}
