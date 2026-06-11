import { Controller } from "@hotwired/stimulus"

// Reloads a turbo-frame on an interval while the tab is visible.
// Attach to a <turbo-frame> with a src:
//   <turbo-frame id="balance" src="/balance"
//                data-controller="poll" data-poll-interval-value="6000">
export default class extends Controller {
  static values = { interval: { type: Number, default: 6000 } }

  connect() {
    this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  refresh() {
    if (document.visibilityState !== "visible") return
    if (typeof this.element.reload === "function") this.element.reload()
  }
}
