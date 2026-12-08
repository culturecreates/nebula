import { Controller } from "@hotwired/stimulus"

// Switches a literal that contains HTML between its rendered view and its HTML source.
// Markup comes from EntityHelper#display_literal.
export default class extends Controller {
  static targets = ["rendered", "source"]

  toggle(event) {
    const showSource = event.target.checked
    this.renderedTarget.hidden = showSource
    this.sourceTarget.hidden = !showSource
  }
}
