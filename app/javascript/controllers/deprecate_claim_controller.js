import { Controller } from "@hotwired/stimulus"

// The shared "Deprecate claim" modal (entity/_deprecate_claim_modal.html.erb). When a
// "Deprecate…" menu item opens it, copy that item's data-* attributes (see
// DeprecationHelper#deprecate_claim_data) into the form and its read-only summary.
export default class extends Controller {
  static targets = ["property", "value", "source", "lists", "reason", "note", "language", "submit"]

  connect() {
    this.fill = this.fill.bind(this)
    // Not a data-action: Stimulus would read the dots in "show.bs.modal" as a key filter.
    this.element.addEventListener("show.bs.modal", this.fill)
  }

  disconnect() {
    this.element.removeEventListener("show.bs.modal", this.fill)
  }

  fill(event) {
    const data = event.relatedTarget?.dataset
    if (!data) return

    this.propertyTarget.textContent = data.claimProperty || ""
    this.valueTarget.textContent = data.claimValue || ""
    this.sourceTarget.textContent = data.claimSource || ""
    this.element.querySelectorAll("[data-claim-field]").forEach((input) => {
      input.value = data[input.dataset.claimField] || ""
    })
    this.listsTarget.replaceChildren(
      ...this.hiddenFields("path_predicates[]", data.pathPredicates),
      ...this.hiddenFields("base_object_content[]", data.baseObjectContent)
    )

    this.reasonTarget.selectedIndex = 0 // the disabled "Choose a reason" prompt
    this.noteTarget.value = ""
    this.languageTarget.value = "en"
    this.toggleSubmit()
  }

  // Deprecate stays disabled until a reason is chosen.
  toggleSubmit() {
    this.submitTarget.disabled = !this.reasonTarget.value
  }

  hiddenFields(name, json) {
    const values = json ? JSON.parse(json) : []
    return values.map((value) => {
      const input = document.createElement("input")
      input.type = "hidden"
      input.name = name
      input.value = value
      return input
    })
  }
}
