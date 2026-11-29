# Browser Extension Design Notes

## Brief

- Product: Cipherbook browser autofill extension.
- User: someone who already syncs an encrypted vault through their own Cipherbook VPS.
- Main job: unlock, find the matching login, and fill it without opening the desktop app.
- Main action: unlock the extension, then choose one credential to fill.
- Style references: the existing Cipherbook warm-neutral Prism palette; compact utility
  surfaces in 1Password and Bitwarden rather than a generic marketing dashboard.
- Avoid: blue-purple gradients, glass effects, large decorative cards, metric blocks,
  excessive rounded containers, and marketing copy inside the extension.
- Technical constraints: Manifest V3 popup, 360-400 px desktop width, keyboard reachable,
  visible focus, reduced-motion support.

## Design Plan

### Direction A: Credential drawer

- A quiet vertical ledger: one search field, dense rows, thin separators, and a narrow
  orange active marker.
- Information order: lock state, search, current-site match, remaining credentials, footer.
- Typography: Segoe UI Variable with Microsoft YaHei UI fallback; strong title weight,
  compact metadata.
- Color: Cipherbook charcoal `#161310`, raised `#292522`, border `#453E38`, text `#F4EEE7`,
  secondary text `#B8AEA3`, orange accent `#FAA251`.
- Signature: the orange spine beside the active/current-site row.
- Risk: could become too dense if every row exposes secondary actions.

### Direction B: Security console

- Dense status console with connection, KDF, revision, and device metadata always visible.
- More technical, but slows down the primary autofill task.
- Rejected: the user opens autofill to fill a login, not to inspect protocol state.

### Selected Direction

Direction A. It extends Cipherbook's established visual identity and spends visual emphasis
on the one row the user is about to fill. Technical details remain in Settings.

## Tokens

```text
base        #161310
raised      #292522
raised-2    #302B27
border      #453E38
text        #F4EEE7
muted       #B8AEA3
accent      #FAA251
success     #6DB88A
warning     #D9A441
danger      #D86D65
radius      10 / 16 / 22 px
motion      120 / 180 / 260 ms ease-out
```

## Layout

```text
┌ Cipherbook                        锁定 ┐
│ 搜索网站、账号或标题                    │
│                                         │
│ ▌ GitHub                               │
│   octocat@example.com        填充       │
│                                         │
│   GitLab                               │
│   octocat@example.com        填充       │
│                                         │
├ 当前 VPS · 6 个账号          设置 锁定 ┤
└─────────────────────────────────────────┘
```

Setup and options use the same ledger rather than nested cards. Numbered labels are used
only where the content is an actual ordered setup sequence.

## Motion

- One short popup reveal.
- Row fill feedback changes in place.
- No looping animation.
- `prefers-reduced-motion: reduce` removes transitions.
