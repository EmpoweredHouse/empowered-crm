import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { renderMermaidSVG } from 'beautiful-mermaid'

const escape = text => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;')
  .replaceAll('>', '&gt;').replaceAll('"', '&quot;')
const link = (url, label) => url.startsWith('https://linear.app/empoweredhouse/')
  ? `<a href="${escape(url)}">${label} ↗</a>` : escape(url)

function image(source) {
  const svg = renderMermaidSVG(source, {
    font: 'Arial', bg: '#f0f5f4', fg: '#163d40', accent: '#087967', padding: 18
  }).replace(/@import url\([^)]*\);/g, '')
  return `data:image/svg+xml;base64,${Buffer.from(svg).toString('base64')}`
}

function diagram(source) {
  if (source.startsWith('https:')) return link(source, 'View previous diagram')
  const vertical = source.replace(/^(\s*(?:flowchart|graph)\s+)LR\b/, '$1TD')
  const mobile = vertical === source ? '' : `<source media="(max-width:600px)" srcset="${image(vertical)}">`
  return `<figure><picture>${mobile}<img alt="Impact diagram" src="${image(source)}"></picture></figure>
    <details><summary>Diagram source</summary><pre>${escape(source)}</pre></details>`
}

const styles = `
*{box-sizing:border-box}
body{margin:0;background:#fafbf9;color:#152f32;font:16px/1.5 system-ui,sans-serif}
main{max-width:980px;margin:auto;padding:clamp(16px,4vw,48px);overflow-wrap:anywhere}
header,.meta{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}
header{border-bottom:2px solid #163d40;padding-bottom:14px}
a,summary{color:#08695f;font-weight:600;font-size:14px}
summary{cursor:pointer;padding:9px 0}
a{text-underline-offset:4px}
h1{font-size:clamp(30px,5vw,46px);line-height:1.12;letter-spacing:-.04em;margin:28px 0 18px}
h2,header b{margin:0;color:#436065;font:700 12px/1.5 system-ui;letter-spacing:.1em;text-transform:uppercase}
h3{margin:0;font-size:19px;line-height:1.4}
.meta{font-size:14px;color:#496368;justify-content:flex-start}
.meta strong{border-radius:5px;padding:3px 10px;color:#085e48;background:#d9f3e7}
.meta .open{color:#87420c;background:#ffebcf}
section{padding:18px 0;border-bottom:1px solid #ccd9d7;break-inside:avoid}
p,pre{margin:5px 0 0;white-space:pre-wrap}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:28px}
figure{margin:15px 0 0;background:#f0f5f4;border-radius:10px;padding:8px;overflow:auto;text-align:center}
img{vertical-align:middle;max-width:100%;height:auto}
aside{border-left:3px solid #087967;padding-left:16px;margin-top:8px}
footer{padding:14px 0;color:#496368;font-size:13px}
code,pre{font:13px/1.5 ui-monospace,monospace}
.history{margin-top:16px;border-top:1px solid #ccd9d7}
@media(max-width:600px){.grid{grid-template-columns:1fr;gap:16px}}
@media print{body{background:white}main{padding:0}figure{overflow:visible}.history{break-before:page}}
`

function round({ event, label }) {
  const entry = event.impactLog
  const pass = event.outcome === 'pass'
  const field = (label, text) => `<div><h2>${label}</h2><p>${escape(text)}</p></div>`
  return `<article>
    <div class="meta"><strong class="${pass ? '' : 'open'}">${pass ? 'Passed' : event.outcome === 'pending' ? 'In review' : 'Open'}</strong>
      ${label} · ${escape(entry.risk)} impact · <code>${escape(event.sha.slice(0, 10))}</code></div>
    <section>${field('What changed', entry.changes)}</section>
    <section class="grid">${field('Decision', entry.decision)}${field('Consequences', entry.consequences)}</section>
    <section>${field('Blast radius', entry.radius)}${diagram(entry.diagram)}</section>
    <section><h2>Socratic challenge</h2><aside><h3>${escape(entry.question)}</h3><p>${escape(entry.answer)}</p></aside></section>
    <section class="grid">${field('Review findings', event.findings)}${field('Simplification', entry.simplicity)}</section>
    <section>${field('Verification', entry.verification)}</section>
    <footer>Reviewer · ${escape(event.session)} &nbsp; / &nbsp; Challenge · ${escape(entry.redSession || event.session)}
      <br>Revision · <code>${escape(event.sha)}</code></footer>
  </article>`
}

export function report(run) {
  const counts = { review: 0, contract_review: 0 }
  const reviews = run.events.filter(e => Object.hasOwn(counts, e.stage)).map(event => {
    const stage = event.stage === 'contract_review' ? 'Contract review' : 'Code review'
    return { event, label: `${stage} · Round ${++counts[event.stage]}` }
  })
  const latest = reviews.pop()
  const history = reviews.map(item => `<details class="history">
    <summary>${item.label} · ${escape(item.event.outcome)} · ${escape(item.event.sha.slice(0, 10))}</summary>
    ${round(item)}</details>`).reverse().join('')
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>${escape(run.issue)} · Review &amp; impact</title><style>${styles}</style></head>
    <body><main><header><b>${escape(run.milestone)} &nbsp; / &nbsp; ${escape(run.issue)}</b>
    ${link(latest.event.impactLog.log, 'Linear evidence')}</header>
    <h1>Review &amp; impact</h1>${round(latest)}${history}</main></body></html>`
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.stdout.write(report(JSON.parse(readFileSync(0, 'utf8'))))
}
