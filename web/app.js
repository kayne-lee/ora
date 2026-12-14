const dial = document.getElementById("arc");
const pointer = document.getElementById("pointer");
const valueEl = document.getElementById("dial-value");
const accountEl = document.getElementById("readout-account");
const resetEl = document.getElementById("dial-reset");
const dialTitle = document.getElementById("dial-title");
const ticksEl = document.getElementById("ticks");
const rows = Array.from(document.querySelectorAll(".readout-table tbody tr"));

const RADIUS = 128;
const CIRC = 2 * Math.PI * RADIUS;
const DEFAULT_LOW = 62;
const DEFAULT_RESET = "resets 1:20 AM";

let currentLow = DEFAULT_LOW;
let animationFrame = 0;
let pinned = null;

function pointAt(percent) {
  const angle = (percent / 100) * Math.PI * 2 - Math.PI / 2;
  return {
    x: 160 + Math.cos(angle) * RADIUS,
    y: 160 + Math.sin(angle) * RADIUS,
    angle,
  };
}

function paint(low) {
  const { x, y } = pointAt(low);
  dial.style.strokeDashoffset = String(CIRC * (1 - low / 100));
  pointer.setAttribute("cx", x.toFixed(2));
  pointer.setAttribute("cy", y.toFixed(2));
  valueEl.textContent = String(Math.round(low));
}

function animateTo(target) {
  cancelAnimationFrame(animationFrame);

  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  if (reduce || Math.abs(target - currentLow) < 0.5) {
    currentLow = target;
    paint(target);
    return;
  }

  const start = currentLow;
  const started = performance.now();
  const duration = 420;

  function frame(now) {
    const t = Math.min(1, (now - started) / duration);
    const eased = 1 - Math.pow(1 - t, 3);
    currentLow = start + (target - start) * eased;
    paint(currentLow);
    if (t < 1) animationFrame = requestAnimationFrame(frame);
  }

  animationFrame = requestAnimationFrame(frame);
}

function select(row) {
  const low = Number(row.dataset.low);
  const account = row.dataset.account;

  rows.forEach((candidate) => candidate.classList.toggle("is-active", candidate === row));
  accountEl.textContent = account;
  resetEl.textContent = row.dataset.reset;
  dialTitle.textContent = `${account}: ${Math.round(low)} percent left`;
  animateTo(low);
}

function selectAll() {
  rows.forEach((row) => row.classList.remove("is-active"));
  accountEl.textContent = "All accounts";
  resetEl.textContent = DEFAULT_RESET;
  dialTitle.textContent = `Lowest rate limit across all accounts: ${DEFAULT_LOW} percent left`;
  animateTo(DEFAULT_LOW);
}

rows.forEach((row) => {
  row.setAttribute("aria-label", `Show ${row.dataset.account} limits`);

  row.addEventListener("mouseenter", () => {
    if (!pinned) select(row);
  });

  row.addEventListener("focus", () => {
    if (!pinned) select(row);
  });

  row.addEventListener("blur", () => {
    if (!pinned) selectAll();
  });

  row.addEventListener("click", () => {
    if (pinned === row) {
      pinned = null;
      selectAll();
      return;
    }
    pinned = row;
    select(row);
  });

  row.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " ") return;
    event.preventDefault();
    row.click();
  });
});

const table = document.querySelector(".readout-table");
if (table) {
  table.addEventListener("mouseleave", () => {
    if (!pinned) selectAll();
  });
}

function buildTicks() {
  if (!ticksEl) return;
  const svgNS = "http://www.w3.org/2000/svg";

  for (let i = 0; i < 72; i++) {
    const angle = (i / 72) * Math.PI * 2 - Math.PI / 2;
    const major = i % 6 === 0;
    const inner = major ? 135 : 140;
    const outer = 146;

    const line = document.createElementNS(svgNS, "line");
    line.setAttribute("x1", (160 + Math.cos(angle) * inner).toFixed(2));
    line.setAttribute("y1", (160 + Math.sin(angle) * inner).toFixed(2));
    line.setAttribute("x2", (160 + Math.cos(angle) * outer).toFixed(2));
    line.setAttribute("y2", (160 + Math.sin(angle) * outer).toFixed(2));
    if (major) line.setAttribute("class", "major");
    ticksEl.appendChild(line);
  }

  const criticalAngle = 0.95 * Math.PI * 2 - Math.PI / 2;
  const critical = document.createElementNS(svgNS, "line");
  critical.setAttribute("x1", (160 + Math.cos(criticalAngle) * 133).toFixed(2));
  critical.setAttribute("y1", (160 + Math.sin(criticalAngle) * 133).toFixed(2));
  critical.setAttribute("x2", (160 + Math.cos(criticalAngle) * 150).toFixed(2));
  critical.setAttribute("y2", (160 + Math.sin(criticalAngle) * 150).toFixed(2));
  critical.setAttribute("class", "critical");
  ticksEl.appendChild(critical);
}

function setupCopy() {
  const button = document.querySelector("[data-copy-target]");
  if (!button) return;
  const code = document.getElementById(button.dataset.copyTarget);
  if (!code) return;

  button.addEventListener("click", async () => {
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

    const original = button.textContent;
    button.textContent = "Copied";
    window.setTimeout(() => {
      button.textContent = original;
    }, 1600);
  });
}

function setupReveal() {
  const elements = Array.from(document.querySelectorAll(".reveal"));
  if (!elements.length) return;

  if (window.matchMedia("(prefers-reduced-motion: reduce)").matches || !("IntersectionObserver" in window)) {
    elements.forEach((element) => element.classList.add("in"));
    return;
  }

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

  elements.forEach((element) => observer.observe(element));
}

buildTicks();
paint(DEFAULT_LOW);
setupCopy();
setupReveal();

const year = document.getElementById("year");
if (year) year.textContent = String(new Date().getFullYear());
