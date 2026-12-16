// The demo swaps sample screenshots locally. It never connects to a task server.
const hero = document.getElementById("hero-screen");
const gallery = document.getElementById("app-screen");
const choices = document.getElementById("choices");
const reset = document.getElementById("reset");
const outcome = document.getElementById("outcome");
const suggestion = outcome.cloneNode(true);
const screens = {
  today: hero.alt,
  agents: gallery.alt,
  steps: "Pack for the coast, with two of five packing steps checked off.",
  evening:
    "The Important list on iPhone in dark mode with the evening landscape.",
};

function showScreen(image, name) {
  image.src = `assets/${name}.webp`;
  image.alt = screens[name];
}

function decide(approved) {
  showScreen(hero, approved ? "steps" : "today");
  outcome.textContent = approved
    ? "Approved. Your packing list now has five steps."
    : "Dismissed. Your original task stays as it was.";
  choices.hidden = true;
  reset.hidden = false;
  reset.focus({ preventScroll: true });
}

const approve = document.getElementById("approve");
approve.addEventListener("click", () => decide(true));
document
  .getElementById("dismiss")
  .addEventListener("click", () => decide(false));
reset.addEventListener("click", () => {
  showScreen(hero, "today");
  outcome.replaceChildren(...suggestion.cloneNode(true).childNodes);
  reset.hidden = true;
  choices.hidden = false;
  approve.focus({ preventScroll: true });
});
choices.hidden = false;

const switcher = document.querySelector(".switcher");
const buttons = switcher.querySelectorAll("button");
for (const button of buttons) {
  button.addEventListener("click", () => {
    showScreen(gallery, button.dataset.screen);
    for (const option of buttons) {
      option.setAttribute("aria-pressed", String(button === option));
    }
  });
}
switcher.hidden = false;

for (const button of document.querySelectorAll("[data-copy]")) {
  const code = document.getElementById(button.dataset.copy);
  const label = button.dataset.copy === "pull" ? "Copy pull" : "Copy setup";
  button.textContent = label;
  button.hidden = false;
  let timer;
  button.addEventListener("click", async () => {
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText(code.textContent);
      button.textContent = "Copied!";
    } catch {
      window.getSelection().selectAllChildren(code);
      button.textContent = "Copy selection manually";
    }
    timer = setTimeout(() => (button.textContent = label), 2500);
  });
}
