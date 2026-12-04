// How evenly the moves of one drag arrived. The viewer sends one every 17 ms: what is far above that the network held back.
const MIN_MOVES = 20;
// Closer together than the viewer sends them: they were held back and came at once.
const BUNCHED_MS = 8;
// About three minutes of moves; a drag has no need of more.
const MAX_MOVES = 10_000;
// The finger rested.
const PAUSE_MS = 1000;

export class DragMeter {
  constructor(now) {
    this.last = now;
    this.gaps = [];
  }

  moved(now) {
    const gap = now - this.last;
    this.last = now;
    if (gap < PAUSE_MS && this.gaps.length < MAX_MOVES) this.gaps.push(gap);
  }

  /** One line for the log, or null for a drag too short to say anything. */
  summary() {
    const n = this.gaps.length;
    if (n < MIN_MOVES) return null;
    const sorted = [...this.gaps].sort((a, b) => a - b);
    const bunched = this.gaps.filter((gap) => gap < BUNCHED_MS).length;
    return `drag: ${n} moves, apart ${sorted[n >> 1]} ms (95%: ${sorted[Math.floor(n * 0.95)]}, longest ${sorted[n - 1]}), ${Math.round((bunched * 100) / n)}% bunched`;
  }
}
