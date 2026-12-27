// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 对齐 android WarmLine.java / ios warm_line.m：加载页与局内菜单顶部的后台预热进度行。

export function warmCount(n: number, roundUp: boolean): string {
  let count: number = Math.floor(n);
  if (count < 0) count = 0;
  if (count < 1000) return count.toString();
  if (count < 10000) {
    const tenths: number = roundUp ? Math.floor((count + 99) / 100) : Math.floor(count / 100);
    return tenths % 10 !== 0 ? Math.floor(tenths / 10).toString() + '.' + (tenths % 10).toString() + 'k' : Math.floor(tenths / 10).toString() + 'k';
  }
  return (roundUp ? Math.floor((count + 999) / 1000) : Math.floor(count / 1000)).toString() + 'k';
}

function fillText(template: string, values: string[]): string {
  let out: string = '';
  let next: number = 0;
  for (let i: number = 0; i < template.length; i++) {
    const ch: string = template.charAt(i);
    if (ch === '%' && next < values.length) {
      const code: string = template.charAt(i + 1);
      if (code === 's' || code === 'd') {
        out += values[next];
        next++;
        i++;
        continue;
      }
    }
    out += ch;
  }
  return out;
}

export function formatWarmLine(p: number[], progressTpl: string, title: string, etaSecTpl: string,
  etaMinTpl: string, firstTpl: string): string {
  if (p.length < 7) return '';
  const phase: number = p[0];
  const total: number = p[2];
  const done: number = p[3];
  const rate1000: number = p[4];
  const firstPending: number = p[6];
  const listLeft: boolean = (phase === 1 || phase === 2) && total > 0 && done < total;
  if (!listLeft && firstPending <= 0) return '';
  let line: string = '';
  if (listLeft) {
    line += fillText(progressTpl, [warmCount(done, false), warmCount(total, true)]);
    if (rate1000 > 0) {
      const secs: number = Math.ceil((total - done) * 1000.0 / rate1000);
      if (secs < 120) line += fillText(etaSecTpl, [Math.max(secs, 1).toString()]);
      else line += fillText(etaMinTpl, [Math.ceil(secs / 60).toString()]);
    }
  } else {
    line += title;
  }
  if (firstPending > 0) line += fillText(firstTpl, [firstPending.toString()]);
  return line;
}
