// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/mydia";
import topbar from "../vendor/topbar";
import ExternalAuthPopup from "./hooks/external_auth_popup";
import DockNav from "./hooks/dock_nav";
import PersistedCheckbox from "./hooks/persisted_checkbox.mjs";
import FlashAutoDismiss from "./hooks/flash_auto_dismiss.mjs";
import TrailerPlayer from "./hooks/trailer_player.mjs";
import GridDensity from "./hooks/grid_density.mjs";
import PluginFrame from "./hooks/plugin_frame";
import PwaInstallMenuItem from "./hooks/pwa_install_menu_item.mjs";
import { initPwaInstall } from "./pwa_install.mjs";
import {
  PasskeyRegister,
  initPasskeyLogin,
  initPasskeySecondFactor,
} from "./hooks/passkey.mjs";
import { LoadMoreSentinel } from "./hooks/load_more_sentinel.mjs";
import { AlphaJumpBar } from "./hooks/alpha_jump_bar.mjs";
import { RailWheel } from "./hooks/rail_wheel.mjs";
import HomeWidgetSort from "./hooks/home_widget_sort.mjs";
import {
  MediaSelection,
  setAllSelected,
  setItemSelected,
  toggleAllSelected,
} from "./hooks/media_selection.mjs";
import { applySelection, fromPayload } from "./theme.mjs";

// Theme toggle hook
const ThemeToggle = {
  mounted() {
    // Update indicator position based on current theme
    const updateIndicator = () => {
      const mode = document.documentElement.getAttribute("data-theme-mode");
      const indicator = this.el.querySelector(".theme-indicator");

      if (!indicator) return;

      const positions = { system: "0%", light: "33.333%", dark: "66.666%" };
      indicator.style.left = positions[mode] || "0%";
    };

    // Update on mount
    updateIndicator();

    // Watch for theme changes
    const observer = new MutationObserver(updateIndicator);
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme-mode"],
    });

    // Store observer to disconnect on unmount
    this.observer = observer;
  },

  destroyed() {
    if (this.observer) {
      this.observer.disconnect();
    }
  },
};

// File download hook for quality profile exports
const DownloadFile = {
  mounted() {
    this.handleEvent("download_file", ({ content, filename, mime_type }) => {
      const blob = new Blob([content], { type: mime_type });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = filename;
      document.body.appendChild(a);
      a.click();
      document.body.removeChild(a);
      URL.revokeObjectURL(url);
    });
  },
};

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");

// Selection sync - listen for custom DOM events dispatched via JS.dispatch
function mediaItemsContainer(e) {
  return e.target.closest("#media-items") || document.getElementById("media-items");
}

document.addEventListener("mydia:select-all", (e) => {
  const container = mediaItemsContainer(e);
  if (container) setAllSelected(container, true);
});

document.addEventListener("mydia:clear-selection", (e) => {
  const container = mediaItemsContainer(e);
  if (container) setAllSelected(container, false);
});

document.addEventListener("mydia:toggle-select-all", (e) => {
  const container = mediaItemsContainer(e);
  if (container) toggleAllSelected(container);
});

// A card's hover checkbox dispatches this on the card itself while it pushes
// start_selection. The click-delegation listener below ignores that click,
// because #media-items has no selection-mode class until the server replies.
document.addEventListener("mydia:start-selection", (e) => {
  setItemSelected(e.target, true);
});

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: {
    ...colocatedHooks,
    ThemeToggle,
    DownloadFile,
    ExternalAuthPopup,
    DockNav,
    PersistedCheckbox,
    FlashAutoDismiss,
    TrailerPlayer,
    PwaInstallMenuItem,
    GridDensity,
    MediaSelection,
    LoadMoreSentinel,
    AlphaJumpBar,
    RailWheel,
    HomeWidgetSort,
    PasskeyRegister,
    PluginFrame,
  },
  // Preserve selection across LiveView DOM patches
  dom: {
    onBeforeElUpdated(from, to) {
      // Preserve data-selected attribute for media item selection
      if (from.dataset && from.dataset.selected === "true") {
        to.dataset.selected = "true";
      }
    },
  },
});

// Show progress bar on live navigation and form submits
topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" });
window.addEventListener("phx:page-loading-start", (_info) => topbar.show(300));
window.addEventListener("phx:page-loading-stop", (_info) => topbar.hide());

// A LiveView saved a theme change (header toggle or profile gallery).
window.addEventListener("phx:theme_changed", (e) => {
  applySelection(
    document.documentElement,
    fromPayload(e.detail),
    window.matchMedia("(prefers-color-scheme: dark)").matches,
    window.localStorage,
    document,
  );
});

// Handle download exports
window.addEventListener("phx:download_export", (e) => {
  const { filename, content, mime_type } = e.detail;
  const blob = new Blob([content], { type: mime_type });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
});

// Copy a link's absolute URL. Stream links are relative, so resolve against
// the page: a.href is already absolute, a button's data-href is not. The
// Clipboard API needs a secure context; on plain-HTTP LAN installs fall back
// to a prompt the user can copy from. On success the element gets
// data-copied for two seconds so its label can say so.
window.addEventListener("mydia:copy-href", (e) => {
  const el = e.target;
  const href = el.href || new URL(el.dataset.href, window.location.href).href;
  const flagCopied = () => {
    el.setAttribute("data-copied", "");
    clearTimeout(el._copiedTimer);
    el._copiedTimer = setTimeout(() => el.removeAttribute("data-copied"), 2000);
  };
  if (navigator.clipboard && window.isSecureContext) {
    navigator.clipboard
      .writeText(href)
      .then(flagCopied)
      .catch(() => window.prompt("Copy this link", href));
  } else {
    window.prompt("Copy this link", href);
  }
});

// daisyUI focus dropdowns stay open while a button inside them has focus.
// Menu items dispatch this after pushing their event so the menu closes.
window.addEventListener("mydia:blur", (e) => e.target.blur());

// connect if there are any LiveViews on the page
liveSocket.connect();

// The login and second-factor pages are controller-rendered, not LiveViews.
initPasskeyLogin(document);
initPasskeySecondFactor(document);

// Media selection - using document-level event delegation since streams replace DOM elements
document.addEventListener("click", (e) => {
  const container = document.getElementById("media-items");
  if (!container || !container.classList.contains("selection-mode")) {
    return;
  }

  const gridItem = e.target.closest(".media-grid-item");
  const listItem = e.target.closest(".media-list-item");
  const item = gridItem || listItem;

  if (!item) return;

  // Don't handle clicks on buttons (like bookmark)
  if (e.target.closest("button")) {
    return;
  }

  setItemSelected(item, item.dataset.selected !== "true");
});

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;

initPwaInstall();

// Register service worker for PWA support
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker
      .register("/service-worker.js")
      .then((registration) => {
        console.log("ServiceWorker registered:", registration.scope);
      })
      .catch((error) => {
        console.log("ServiceWorker registration failed:", error);
      });
  });
}

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener(
    "phx:live_reload:attached",
    ({ detail: reloader }) => {
      // Enable server log streaming to client.
      // Disable with reloader.disableServerLogs()
      reloader.enableServerLogs();

      // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
      //
      //   * click with "c" key pressed to open at caller location
      //   * click with "d" key pressed to open at function component definition location
      let keyDown;
      window.addEventListener("keydown", (e) => (keyDown = e.key));
      window.addEventListener("keyup", (e) => (keyDown = null));
      window.addEventListener(
        "click",
        (e) => {
          if (keyDown === "c") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtCaller(e.target);
          } else if (keyDown === "d") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtDef(e.target);
          }
        },
        true,
      );

      window.liveReloader = reloader;
    },
  );
}
