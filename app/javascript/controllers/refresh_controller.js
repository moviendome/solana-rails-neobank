import { Controller } from "@hotwired/stimulus"

// Re-visits the current page on an interval — Turbo-safe replacement for
// <meta http-equiv="refresh">. The timer disconnects when the element leaves
// the DOM, so navigating away actually stops the refreshing.
export default class extends Controller {
  static values = { interval: { type: Number, default: 2000 } }

  connect() {
    this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  refresh() {
    if (document.visibilityState !== "visible") return
    window.Turbo ? window.Turbo.visit(window.location.href, { action: "replace" }) : window.location.reload()
  }
}
