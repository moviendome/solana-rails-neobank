import { Controller } from "@hotwired/stimulus"

// Reloads a turbo-frame on an interval while the tab is visible.
// Because Stimulus disconnects when the element leaves the DOM, the timer
// dies with the screen — unlike <meta http-equiv="refresh">, which survives
// Turbo page swaps and yanks users back to the page that registered it.
//
// Two usage shapes:
//   <turbo-frame src="/balance" data-controller="poll">           — eager frame
//   <turbo-frame data-controller="poll" data-poll-url-value="/x"> — inline-rendered
//     frame; src is set lazily on the first tick so the initial page render
//     isn't double-fetched.
export default class extends Controller {
  static values = {
    interval: { type: Number, default: 6000 },
    url: String
  }

  connect() {
    this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  refresh() {
    if (document.visibilityState !== "visible") return

    if (!this.element.src && this.hasUrlValue) {
      this.element.src = this.urlValue // first tick: arms the frame, triggers a load
    } else if (typeof this.element.reload === "function") {
      this.element.reload()
    }
  }
}
