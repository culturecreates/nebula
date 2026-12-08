import ReadMore from "@stimulus-components/read-more"

// @stimulus-components/read-more, plus a Safari workaround. The library expands the text
// by removing -webkit-line-clamp, but Safari keeps a nested block (e.g. the <p> of an
// HTML value inside its wrapper span) laid out at the clamped height. Hiding and
// re-showing the content box makes Safari rebuild its layout.
export default class extends ReadMore {
  show(event) {
    super.show(event)
    this.relayout()
  }

  hide(event) {
    super.hide(event)
    this.relayout()
  }

  relayout() {
    const content = this.contentTarget
    content.style.display = "none"
    void content.offsetHeight // force layout while hidden
    content.style.display = ""
  }
}
