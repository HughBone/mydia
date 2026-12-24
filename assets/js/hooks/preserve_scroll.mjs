// Keeps a scrollable list's scroll position across LiveView re-renders.
//
// A list rebuilt by a stream reset (or a parent row re-rendered around it)
// can come back as a fresh element scrolled to the top, mid-edit. The last
// position is remembered per element id; a list remounted under the same id
// shortly after the old one went away (a re-render, not the user closing and
// reopening it) gets that position back.

const REMOUNT_WINDOW_MS = 2000;
const positions = new Map();

const PreserveScroll = {
  mounted() {
    const saved = positions.get(this.el.id);
    if (saved && saved.removedAt && Date.now() - saved.removedAt < REMOUNT_WINDOW_MS) {
      this.el.scrollTop = saved.top;
    }
    positions.set(this.el.id, { top: this.el.scrollTop, removedAt: null });

    this.onScroll = () => {
      positions.set(this.el.id, { top: this.el.scrollTop, removedAt: null });
    };
    this.el.addEventListener("scroll", this.onScroll, { passive: true });
  },

  beforeUpdate() {
    this.top = this.el.scrollTop;
  },

  updated() {
    if (this.top != null && this.el.scrollTop !== this.top) this.el.scrollTop = this.top;
  },

  destroyed() {
    this.el.removeEventListener("scroll", this.onScroll);
    const saved = positions.get(this.el.id);
    if (saved) positions.set(this.el.id, { ...saved, removedAt: Date.now() });
  },
};

export default PreserveScroll;
