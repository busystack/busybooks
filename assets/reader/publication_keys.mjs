import { tabTarget } from './reading_geometry.mjs'

// Leave text entry, composition and platform editing shortcuts to the document.
export function isTextInput(event) {
    return event.defaultPrevented || event.isComposing || event.keyCode === 229 ||
        event.getModifierState?.('AltGraph') || event.target?.isContentEditable ||
        ['INPUT', 'TEXTAREA', 'SELECT'].includes(event.target?.tagName)
}

const arrows = ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']
const pageKeys = ['PageUp', 'PageDown']
const selectionKeys = [...arrows, ...pageKeys]
const modifiers = ['Shift', 'Control', 'Alt', 'Meta', 'AltGraph', 'Dead', 'Process', 'Unidentified']

// Region selection has its own keyboard controls. Only trusted events can
// invoke application commands after those controls have declined the event.
export function publicationKey(event, { dialogOpen, comic }) {
    const { key, code, ctrlKey, altKey, metaKey, shiftKey } = event
    if (!event.isTrusted || modifiers.includes(key)) return
    const modified = ctrlKey || altKey || metaKey
    if (dialogOpen && key === 'Escape') return 'closeDialog'
    if (dialogOpen && !modified) return
    if (ctrlKey && !altKey && !metaKey) {
        if (!shiftKey && ['c', 'a', 'v', 'x', 'y', 'z', 'insert'].includes(key.toLowerCase())) return
        if (code !== 'NumpadEnter' && (arrows.includes(key) || key === 'Enter' || key === ' ')) return
    }
    if (!modified) {
        if (comic && (key === 'Home' || key === 'End')) return 'comicEdge'
        if (shiftKey && selectionKeys.includes(key)) return 'extend'
        if (shiftKey && key === 'F10') return
        if (key === 'Tab') return 'tab'
    }
    if (key === ' ' && event.target?.matches?.('.annotation-indicator')) return
    if (modified || /^F(?:[1-9]|1[0-9]|2[0-4])$/.test(key) ||
        ['Escape', 'ArrowRight', 'ArrowLeft', 'PageDown', 'PageUp', ' '].includes(key)) {
        return 'command'
    }
    if (isNavigationKey(key)) return 'native'
}

export function isNavigationKey(key) {
    return selectionKeys.includes(key) || key === 'Home' || key === 'End'
}

export function extendSelection(event, currentRange, textRoot) {
    const { currentTarget: doc, key } = event
    const selected = doc.getSelection?.() ?? document.getSelection()
    if (!selected.rangeCount) {
        if (currentRange?.startContainer.ownerDocument === doc) {
            const caret = currentRange.cloneRange()
            caret.collapse(true)
            selected.addRange(caret)
        } else {
            const first = doc.createTreeWalker(textRoot, NodeFilter.SHOW_TEXT).nextNode()
            if (first) {
                const caret = doc.createRange()
                caret.setStart(first, 0)
                caret.collapse(true)
                selected.addRange(caret)
            }
        }
    }
    const style = getComputedStyle(selected.anchorNode?.parentElement ?? doc.documentElement)
    const vertical = style.writingMode.startsWith('vertical')
    const horizontalArrow = key === 'ArrowLeft' || key === 'ArrowRight'
    const inline = vertical ? !horizontalArrow : horizontalArrow
    const direction = horizontalArrow ? (key === 'ArrowLeft' ? 'left' : 'right')
        : (key === 'ArrowUp' || key === 'PageUp') ? 'backward' : 'forward'
    const unit = pageKeys.includes(key) ? 'paragraph' : inline ? 'character' : 'line'
    selected.modify?.('extend', direction, unit)
}

export function publicationTabTarget(doc, backwards, content, indicators) {
    const frame = doc.defaultView?.frameElement
    const origin = frame?.getBoundingClientRect()
    const sx = origin && frame.clientWidth ? origin.width / frame.clientWidth : 1
    const sy = origin && frame.clientHeight ? origin.height / frame.clientHeight : 1
    const candidates = doc.querySelectorAll('a[href],[tabindex]:not([tabindex="-1"]),button:not([disabled])')
    const visible = [...candidates].filter(element => {
        if (element === doc.body || element === content) return false
        const rect = element.getBoundingClientRect()
        const left = (origin?.left ?? 0) + rect.left * sx
        const top = (origin?.top ?? 0) + rect.top * sy
        return rect.width > 0 && rect.height > 0 && left + rect.width * sx > 0 &&
            top + rect.height * sy > 0 && left < content.clientWidth && top < content.clientHeight
    })
    const target = tabTarget(visible, doc.activeElement, backwards)
    if (target || !frame || backwards) return target
    return [...indicators.values()].find(marker => !marker.disabled) ?? null
}
