// Loaded only by the WKWebView capability probe.
(async () => {
    const result = {scheme: location.protocol, secure: isSecureContext, bridge: true}
    const check = async (key, test) => {
        let timer
        try {
            if (!await Promise.race([test(), new Promise((_, reject) => {
                timer = setTimeout(() => reject(Error('timeout')), 10000)
            })])) throw Error('unexpected result')
            result[key] = true
        } catch (e) { result[key] = String(e).slice(0, 300) }
        finally { clearTimeout(timer) }
    }
    const pdf = './vendor/pdfjs/'
    await Promise.all([
        check('pdfRuntime', () => new Map().getOrInsertComputed('pdf', () => 1) === 1
            && Uint8Array.of(0xab).toHex() === 'ab'),
        check('module', async () => {
            await import('./vendor/foliate/view.js')
            return customElements.get('foliate-view') && (await import(pdf+'pdf.mjs')).version === '5.5.207'
        }),
        check('fetch', async () => (await (await fetch('./reader.css')).text()).length > 100),
        check('mime', async () => {
            for (const [path, type] of [['bootstrap.js','text/javascript'],['reader.css','text/css'],[pdf+'pdf.mjs','text/javascript'],[pdf+'wasm/jbig2.wasm','application/wasm']]) {
                const r = await fetch(path)
                if (!r.ok || r.headers.get('content-type')?.split(';')[0] !== type) throw Error(path)
            }
            return true
        }),
        check('sha256', async () => {
            const hash = await crypto.subtle.digest('SHA-256',new TextEncoder().encode('abc'))
            return Array.from(new Uint8Array(hash), n => n.toString(16).padStart(2,'0')).join('') ===
                'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
        }),
        check('iframe', () => new Promise(resolve => {
            const frame = document.createElement('iframe')
            frame.src = URL.createObjectURL(new Blob(['<p>BusyBooks</p>'],{type:'text/html'}))
            frame.onload = () => {
                const el = frame.contentDocument?.querySelector('p')
                resolve(el?.innerText === 'BusyBooks' && el.offsetHeight > 0)
                URL.revokeObjectURL(frame.src)
            }
            document.body.append(frame)
        })),
        check('worker', () => new Promise((resolve,reject) => {
            const w = new Worker(pdf+'pdf.worker.mjs',{type:'module'})
            w.onmessage = e => { if(e.data.action==='ready'){ w.terminate(); resolve(true) } }
            w.onerror = e => {w.terminate(); reject(Error(e.message || 'module worker load failed'))}
        })),
        check('wasm', async () => {
            await WebAssembly.compileStreaming(fetch(pdf+'wasm/jbig2.wasm'))
            const {instance} = await WebAssembly.instantiate(Uint8Array.of(
                0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,3,2,1,0,7,5,1,1,120,0,0,10,6,1,4,0,65,42,11))
            return instance.exports.x()===42
        }),
        check('canvas', async () => {
            const c=document.createElement('canvas').getContext('2d')
            c.fillStyle='red'; c.fillRect(0,0,2,2)
            return c.getImageData(0,0,1,1).data[0]===255
        }),
        check('resize', () => new Promise(resolve => {
            const o = new ResizeObserver(([e])=>{if(e.contentRect.width>0){o.disconnect(); resolve(true)}})
            o.observe(document.body)
        })),
        check('range', async () => {
            const r=document.createRange()
            r.selectNodeContents(document.querySelector('h1'))
            getSelection().removeAllRanges()
            getSelection().addRange(r)
            return getSelection().toString()==='BusyBooks'
        })
    ])
    window.webkit.messageHandlers.busybooks.postMessage(JSON.stringify(result))
    document.body.innerText = JSON.stringify(result, null, 2)
})()
