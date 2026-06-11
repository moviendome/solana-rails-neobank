// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// Flash banners are one-shot: strip them before Turbo snapshots the page,
// so back-navigation never resurfaces a stale "Money added" notice.
document.addEventListener("turbo:before-cache", () => {
  document.querySelectorAll(".flash").forEach((el) => el.remove())
})
