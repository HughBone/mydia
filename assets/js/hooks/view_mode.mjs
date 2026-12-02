// Keeps the Libraries view mode (grid or list) in a per-browser cookie,
// shared by every library. Mirrors grid_density.mjs: the cookie is written
// only after the server accepts a toggle (`view_mode:saved`), and
// MydiaWeb.Plugs.ViewModeCookie reads it on the next HTTP request. A live
// navigation keeps the socket's old session, so on mount the hook re-sends
// the stored value when it differs from the rendered toggle.

export const COOKIE_NAME = "mydia_view_mode";
export const MODES = ["grid", "list"];

const ONE_YEAR_SECONDS = 60 * 60 * 24 * 365;

export function readViewModeCookie(cookieString) {
  for (const part of (cookieString || "").split(";")) {
    const [name, ...rest] = part.trim().split("=");

    if (name === COOKIE_NAME) {
      const value = rest.join("=");
      return MODES.includes(value) ? value : null;
    }
  }

  return null;
}

const ViewMode = {
  mounted() {
    this.handleEvent("view_mode:saved", ({ mode }) => {
      if (MODES.includes(mode)) {
        document.cookie = `${COOKIE_NAME}=${mode}; path=/; max-age=${ONE_YEAR_SECONDS}; SameSite=Lax`;
      }
    });

    const stored = readViewModeCookie(document.cookie);

    if (stored && stored !== this.el.dataset.value) {
      this.pushEvent("toggle_view", { mode: stored });
    }
  },
};

export default ViewMode;
