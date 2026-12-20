const root = document.documentElement;
const body = document.body;
const themeButton = document.getElementById("theme-toggle");
const themeMeta = document.querySelector('meta[name="theme-color"]');

function resolvedTheme() {
  if (root.dataset.theme) return root.dataset.theme;
  return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

function syncThemeMeta() {
  if (themeMeta) themeMeta.content = resolvedTheme() === "dark" ? "#0d0f12" : "#e9edf2";
}

const themeParam = new URLSearchParams(window.location.search).get("theme");
const savedTheme = localStorage.getItem("tokamak-theme");
if (themeParam === "light" || themeParam === "dark") {
  root.dataset.theme = themeParam;
} else if (savedTheme === "light" || savedTheme === "dark") {
  root.dataset.theme = savedTheme;
}
syncThemeMeta();

if (themeButton) {
  themeButton.addEventListener("click", () => {
    const next = resolvedTheme() === "dark" ? "light" : "dark";
    root.dataset.theme = next;
    localStorage.setItem("tokamak-theme", next);
    syncThemeMeta();
  });
}

window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
  if (!root.dataset.theme) syncThemeMeta();
});

const desktop = document.getElementById("desktop");
const ringButton = document.getElementById("menubar-ring");

function setPopoverOpen(open) {
  if (!desktop) return;
  desktop.classList.toggle("is-closed", !open);
  if (ringButton) ringButton.setAttribute("aria-expanded", String(open));
}

if (desktop && ringButton) {
  ringButton.addEventListener("click", () => {
    setPopoverOpen(desktop.classList.contains("is-closed"));
  });
}

const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

if (body.classList.contains("demo")) {
  setPopoverOpen(false);
  window.setTimeout(() => {
    setPopoverOpen(true);
    window.setTimeout(() => root.classList.add("is-ready"), 320);
  }, 700);
  // Show the hover forecast on the row that has one, as if the pointer rested on it.
  const forecastRow = document.querySelector(".window-row .out")?.closest(".window-row");
  if (forecastRow) {
    window.setTimeout(() => forecastRow.classList.add("is-open"), 2200);
    window.setTimeout(() => forecastRow.classList.remove("is-open"), 4600);
  }
  window.setTimeout(() => setPopoverOpen(false), 5200);
} else {
  requestAnimationFrame(() => root.classList.add("is-ready"));
}

const revealElements = Array.from(document.querySelectorAll(".reveal"));

if (!revealElements.length) {
  // nothing to reveal
} else if (reducedMotion || !("IntersectionObserver" in window)) {
  revealElements.forEach((element) => element.classList.add("in"));
} else {
  const observer = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (!entry.isIntersecting) return;
        entry.target.classList.add("in");
        observer.unobserve(entry.target);
      });
    },
    { rootMargin: "0px 0px -8% 0px", threshold: 0.08 }
  );

  revealElements.forEach((element) => observer.observe(element));
}

const copyButton = document.querySelector("[data-copy-target]");
if (copyButton) {
  const code = document.getElementById(copyButton.dataset.copyTarget);
  if (code) {
    copyButton.addEventListener("click", async () => {
      const commands = Array.from(code.querySelectorAll(".cmd"))
        .map((line) => line.textContent.trim())
        .join("\n");

      try {
        await navigator.clipboard.writeText(commands);
      } catch {
        const area = document.createElement("textarea");
        area.value = commands;
        area.setAttribute("readonly", "");
        area.style.position = "fixed";
        area.style.opacity = "0";
        document.body.appendChild(area);
        area.select();
        document.execCommand("copy");
        area.remove();
      }

      const original = copyButton.textContent;
      copyButton.textContent = "Copied";
      window.setTimeout(() => {
        copyButton.textContent = original;
      }, 1600);
    });
  }
}

// Touch screens have no hover: a tap toggles a row's reset and forecast.
document.querySelectorAll(".window-row[tabindex]").forEach((row) => {
  row.addEventListener("click", () => row.classList.toggle("is-open"));
});

const year = document.getElementById("year");
if (year) year.textContent = String(new Date().getFullYear());
