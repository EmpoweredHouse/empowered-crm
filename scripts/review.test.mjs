import test from 'node:test'
import assert from 'node:assert/strict'
import { report } from './review.mjs'

const log = 'https://linear.app/empoweredhouse/document/test'
const entry = { log, risk: 'local', diagram: 'flowchart LR\n A --> B', changes: 'Change',
  consequences: 'Effect', decision: 'Decision', radius: 'View', question: 'What breaks?',
  answer: 'Nothing observed', simplicity: 'Reuse', verification: 'test log' }
const first = { stage: 'review', session: 'r1', outcome: 'fail', findings: 'old finding',
  sha: 'a'.repeat(40), impactLog: entry }
const run = { issue: 'GRO-1', milestone: 'A1', events: [first] }

test('shows newest review first, keeps previous evidence, escapes text and embeds SVG', () => {
  const fix = { ...first, session: 'r2', outcome: 'pass', sha: 'b'.repeat(40),
    findings: '<script>fixed</script>', impactLog: { ...entry, redSession: 'independent' } }
  const html = report({ ...run, events: [first, {stage:'build'}, fix] })
  assert.ok(html.indexOf('&lt;script&gt;fixed') < html.indexOf('old finding'))
  assert.doesNotMatch(html, /<script|undefined/)
  for (const value of ['<source media=', 'data:image/svg+xml;base64,', first.sha, fix.sha, 'independent', 'Open', 'Passed'])
    assert.ok(html.includes(value), value)
})

test('links an unchanged diagram back to the original evidence', () => {
  const diagram = log + '#diagram'
  const html = report({ ...run, events: [{...first, impactLog: {...entry, diagram}}] })
  assert.ok(html.includes('href="' + diagram + '"'))
})
