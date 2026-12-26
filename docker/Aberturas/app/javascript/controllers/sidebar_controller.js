import { Controller } from "@hotwired/stimulus"

// Toggles the off-canvas sidebar below the lg breakpoint; at lg and up the
// sidebar stays fixed open and this controller has nothing to do.
export default class extends Controller {
  static targets = ["panel", "backdrop"]

  toggle() {
    if (this.panelTarget.classList.contains("-translate-x-full")) {
      this.open()
    } else {
      this.close()
    }
  }

  open() {
    this.panelTarget.classList.remove("-translate-x-full")
    this.backdropTarget.classList.remove("hidden")
  }

  close() {
    this.panelTarget.classList.add("-translate-x-full")
    this.backdropTarget.classList.add("hidden")
  }
}
