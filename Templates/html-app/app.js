let taps = 0;
const button = document.querySelector("#tap");
const count = document.querySelector("#count");

button.addEventListener("click", () => {
  taps += 1;
  count.textContent = `${taps} tap${taps === 1 ? "" : "s"}`;
  window.cider?.haptic("light");
  console.log("tapped", { taps });
});

console.log("App started");
