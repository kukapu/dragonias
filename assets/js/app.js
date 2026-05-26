// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "../vendor/topbar"

const ScrollControl = {
  mounted() {
    this.autoScroll = true
    this.lastScrollTop = 0
    this.container = null
    this.button = null
    this.handleScroll = this.handleScroll.bind(this)
    this.handleResumeClick = this.handleResumeClick.bind(this)

    this.el.scrollControl = this
    this.bindElements()
    this.updateButton()
  },
  updated() {
    this.bindElements()
    this.updateButton()
  },
  destroyed() {
    this.container?.removeEventListener("scroll", this.handleScroll)
    this.button?.removeEventListener("click", this.handleResumeClick)

    if (this.el.scrollControl === this) delete this.el.scrollControl
  },
  bindElements() {
    const nextContainer = this.el.querySelector(".chat-scroll")
    const nextButton = this.el.querySelector("[data-scroll-resume]")

    if (nextContainer !== this.container) {
      this.container?.removeEventListener("scroll", this.handleScroll)
      this.container = nextContainer
      this.container?.addEventListener("scroll", this.handleScroll, {passive: true})
      this.lastScrollTop = this.container?.scrollTop || 0
    }

    if (nextButton !== this.button) {
      this.button?.removeEventListener("click", this.handleResumeClick)
      this.button = nextButton
      this.button?.addEventListener("click", this.handleResumeClick)
    }
  },
  handleScroll() {
    if (!this.container) return

    const scrollTop = this.container.scrollTop
    const movedUp = scrollTop < this.lastScrollTop - 2

    if (movedUp && !this.isNearBottom()) {
      this.autoScroll = false
    } else if (this.isNearBottom()) {
      this.autoScroll = true
    }

    this.lastScrollTop = scrollTop
    this.updateButton()
  },
  handleResumeClick(event) {
    event.preventDefault()
    this.autoScroll = true
    this.scrollToBottom({smooth: true})
    this.updateButton()
  },
  scrollToBottomIfAutomatic() {
    if (!this.autoScroll) return

    this.scrollToBottom({smooth: false})
  },
  scrollToBottom({smooth}) {
    if (!this.container) return

    this.container.scrollTo({
      top: this.container.scrollHeight,
      behavior: smooth ? "smooth" : "auto"
    })
    this.lastScrollTop = this.container.scrollTop
  },
  isNearBottom() {
    if (!this.container) return true

    return this.container.scrollHeight - (this.container.scrollTop + this.container.clientHeight) <= 12
  },
  updateButton() {
    if (!this.button) return

    this.button.hidden = this.autoScroll
    this.button.setAttribute("aria-hidden", this.autoScroll ? "true" : "false")
  }
}

const DiceHistoryNav = {
  mounted() {
    this.highlightTimer = null
    this.handleClick = this.handleClick.bind(this)
    this.handleDocumentClick = this.handleDocumentClick.bind(this)
    this.el.addEventListener("click", this.handleClick)
    document.addEventListener("click", this.handleDocumentClick)
  },
  destroyed() {
    this.el.removeEventListener("click", this.handleClick)
    document.removeEventListener("click", this.handleDocumentClick)
    clearTimeout(this.highlightTimer)
  },
  handleClick(event) {
    const trigger = event.target.closest("[data-roll-target]")
    if (!trigger || !this.el.contains(trigger)) return

    event.preventDefault()

    const target = document.getElementById(trigger.dataset.rollTarget)
    if (!target) return

    this.el.open = false

    target.scrollIntoView({
      behavior: this.prefersReducedMotion() ? "auto" : "smooth",
      block: "center",
      inline: "nearest"
    })
    this.highlightTarget(target)
  },
  handleDocumentClick(event) {
    if (!this.el.open) return

    const popover = this.el.querySelector(".dice-history-popover")
    const toggle = this.el.querySelector("summary")
    if (popover?.contains(event.target) || toggle?.contains(event.target)) return

    this.el.open = false
  },
  highlightTarget(target) {
    target.classList.remove("dice-roll-target-highlight")
    void target.offsetWidth
    target.classList.add("dice-roll-target-highlight")

    clearTimeout(this.highlightTimer)
    this.highlightTimer = setTimeout(() => {
      target.classList.remove("dice-roll-target-highlight")
    }, 1400)
  },
  prefersReducedMotion() {
    return window.matchMedia("(prefers-reduced-motion: reduce)").matches
  }
}

const Typewriter = {
  mounted() {
    this.timers = []
    this.scrollFrame = null
    this.eventId = this.el.dataset.eventId
    this.animated = false
    this.notifiedDone = false
    this.animateText()
  },
  updated() {
    const nextEventId = this.el.dataset.eventId

    if (nextEventId !== this.eventId) {
      this.clearTimers()
      this.eventId = nextEventId
      this.animated = false
      this.notifiedDone = false
    }

    if (this.el.dataset.animate === "true" && !this.animated) {
      this.animateText()
    }
  },
  destroyed() {
    this.clearTimers()
  },
  animateText() {
    const el = this.el
    const contentEl = el.querySelector(".typewriter-content")
    if (!contentEl) return

    if (this.animated) return
    this.clearTimers()
    this.animated = true

    const blocks = contentEl.querySelectorAll(".tw-block")
    if (blocks.length === 0) {
      this.notifyDone()
      return
    }

    blocks.forEach(b => b.style.visibility = "hidden")
    el.style.visibility = "visible"

    let totalDelay = 0
    const charDelay = 12
    const blockPause = 200

    blocks.forEach((block, blockIdx) => {
      const text = block.dataset.fullText || block.textContent
      block.dataset.fullText = text
      const chars = [...text]
      block.textContent = ""
      block.style.visibility = "visible"

      if (blockIdx > 0) totalDelay += blockPause

      const startDelay = totalDelay

      chars.forEach((char, i) => {
        const timer = setTimeout(() => {
          block.textContent = chars.slice(0, i + 1).join("")
          this.scrollToBottom()
        }, startDelay + (i * charDelay))
        this.timers.push(timer)
      })

      totalDelay = startDelay + (chars.length * charDelay)
    })

    const doneTimer = setTimeout(() => {
      this.notifyDone()
    }, totalDelay + 250)
    this.timers.push(doneTimer)
  },
  notifyDone() {
    if (this.notifiedDone) return

    this.notifiedDone = true
    this.pushEvent("typewriter_done", { event_id: this.el.dataset.eventId })
  },
  clearTimers() {
    ;(this.timers || []).forEach(timer => clearTimeout(timer))
    this.timers = []
    if (this.scrollFrame) cancelAnimationFrame(this.scrollFrame)
    this.scrollFrame = null
  },
  scrollToBottom() {
    if (this.scrollFrame) return

    this.scrollFrame = requestAnimationFrame(() => {
      this.scrollFrame = null
      this.scrollController()?.scrollToBottomIfAutomatic()
    })
  },
  scrollController() {
    return this.el.closest(".chat-panel")?.scrollControl
  }
}

const DICE_ROLL_DURATION = 1500
const DICE_REVEAL_DELAY = 350
const DICE_HIDE_DELAY = 1800

const DiceRollModal = {
  mounted() {
    this.intervals = []
    this.timeouts = []
    this.currentRollId = null
    this.closeButton = this.el.querySelector("[data-close-dice-modal]")
    this.handleClose = this.hide.bind(this)
    this.closeButton?.addEventListener("click", this.handleClose)
    this.maybeAnimateRoll()
  },
  updated() {
    this.maybeAnimateRoll()
  },
  destroyed() {
    this.clearTimers()
    this.closeButton?.removeEventListener("click", this.handleClose)
  },
  maybeAnimateRoll() {
    const nextRollId = this.el.dataset.rollId

    if (!nextRollId) return
    if (nextRollId === this.currentRollId) return

    this.currentRollId = nextRollId
    this.clearTimers()
    this.el.hidden = false
    this.startRollingAnimation()
  },
  startRollingAnimation() {
    const faces = Array.from(this.el.querySelectorAll(".die-face"))
    const totalEl = this.el.querySelector(".die-total")
    const totalValueEl = this.el.querySelector(".die-total-value")
    const summaryEl = this.el.querySelector(".die-summary")
    const finalTotal = totalValueEl?.dataset?.finalValue || totalValueEl?.textContent || ""

    if (totalEl) {
      totalEl.classList.remove("die-total-revealed")
      totalEl.classList.add("die-total-pending")
    }

    if (totalValueEl) {
      totalValueEl.dataset.finalValue = finalTotal
      totalValueEl.textContent = "?"
    }

    if (summaryEl) {
      summaryEl.dataset.finalText = summaryEl.dataset.finalText || summaryEl.textContent
      summaryEl.style.opacity = "0"
    }

    faces.forEach(face => {
      const valueEl = face.querySelector(".die-value")
      if (!valueEl) return

      const finalValue = valueEl.dataset.finalValue || valueEl.textContent
      const sides = parseInt(valueEl.dataset.sides || face.dataset.sides || "20", 10) || 20
      valueEl.dataset.finalValue = finalValue
      face.classList.remove("die-settled")
      face.classList.add("die-rolling")

      const interval = setInterval(() => {
        valueEl.textContent = String(Math.floor(Math.random() * sides) + 1)
      }, 75)
      this.intervals.push(interval)

      const settleTimeout = setTimeout(() => {
        clearInterval(interval)
        valueEl.textContent = finalValue
        face.classList.remove("die-rolling")
        face.classList.add("die-settled")
      }, DICE_ROLL_DURATION + Math.random() * 250)
      this.timeouts.push(settleTimeout)
    })

    const revealTimeout = setTimeout(() => {
      if (totalEl) {
        totalEl.classList.remove("die-total-pending")
        totalEl.classList.add("die-total-revealed")
      }
      if (totalValueEl) {
        totalValueEl.textContent = finalTotal
      }
      if (summaryEl) {
        summaryEl.style.opacity = "1"
      }
    }, DICE_ROLL_DURATION + DICE_REVEAL_DELAY)
    this.timeouts.push(revealTimeout)

    const hideTimeout = setTimeout(() => this.hide(), DICE_ROLL_DURATION + DICE_REVEAL_DELAY + DICE_HIDE_DELAY)
    this.timeouts.push(hideTimeout)
  },
  hide() {
    const closingRollId = this.currentRollId
    this.clearTimers()
    this.el.hidden = true

    if (closingRollId) {
      this.currentRollId = null
      this.pushEvent("dice_modal_closed", { roll_id: closingRollId })
    }
  },
  clearTimers() {
    this.intervals.forEach(id => clearInterval(id))
    this.timeouts.forEach(id => clearTimeout(id))
    this.intervals = []
    this.timeouts = []
  }
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: { ScrollControl, DiceHistoryNav, Typewriter, DiceRollModal },
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
