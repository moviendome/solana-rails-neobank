import { Controller } from "@hotwired/stimulus"

// Masks the balance behind •••• with an eye toggle, Revolut-style.
// State persists in localStorage and re-applies on connect — which also
// runs after every realtime broadcast swaps the balance in, so the
// choice survives live updates.
const STORAGE_KEY = "lamport:balance-visible"

export default class extends Controller {
  static targets = ["eyeOpen", "eyeClosed"]

  connect() {
    this.apply(localStorage.getItem(STORAGE_KEY) === "1")
  }

  toggle() {
    const revealed = this.element.dataset.revealed !== "true"
    localStorage.setItem(STORAGE_KEY, revealed ? "1" : "0")
    this.apply(revealed)
  }

  apply(revealed) {
    this.element.dataset.revealed = revealed
    if (this.hasEyeOpenTarget) this.eyeOpenTarget.hidden = revealed
    if (this.hasEyeClosedTarget) this.eyeClosedTarget.hidden = !revealed
  }
}
