# List the layers of a file

A PDF calls its layers optional content groups. `layers` in `nimPDFio/doc/layers` returns
all of them, which is what a viewer needs for its layer panel. The first half of this
example writes a small map with two layers, so that there is something to read. The end
is about [what a choice of layers shows](#what-a-choice-of-layers-shows):

```nim
import std/strutils
import nimPDFio/[filewriter, objects, reader]
import nimPDFio/doc/layers

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func layer(name: string): PdfObject =
  dict({"Type": toPdf(PdfName("OCG")), "Name": toPdf(name)})

var w = initPdfWriter()
let roads = toPdf(w.add(layer("Roads")))
let paths = toPdf(w.add(layer("Footpaths")))
let order = toPdf(@[roads, toPdf(@[paths])])
let config = dict({"Order": order, "OFF": toPdf(@[paths])})
let properties = dict({"OCGs": toPdf(@[roads, paths]), "D": config})
let noPages = dict({"Kids": toPdf(newSeq[PdfObject]()), "Count": toPdf(0)})
let catalog = dict(
  {
    "Type": toPdf(PdfName("Catalog")),
    "Pages": toPdf(w.add(noPages)),
    "OCProperties": properties,
  }
)
w.finish(w.add(catalog))

var r = openPdf(w.take())
let map = r.layers
for entry in map.panel:
  let indent = if entry.parent >= 0: "  " else: ""
  if entry.layer == NoLayer:
    echo indent, entry.label
  else:
    let layer = map[entry.layer]
    echo indent, if layer.on: "[x] " else: "[ ] ", layer.name
doAssert map.states == @[true, false]

# Content marked with this shows when one of the two layers is off.
let mark = dict(
  {
    "Type": toPdf(PdfName("OCMD")),
    "OCGs": toPdf(@[roads, paths]),
    "P": toPdf(PdfName("AnyOff")),
  }
)
let rule = r.layerRule(map, mark)
doAssert rule.visible(map.states)
doAssert not rule.visible([true, true])
```

A `LayerId` is an index into `list`, and `map[id]` borrows that layer. The state, the lock,
the panel and the radio groups are those of the file's default configuration.

| Field of a layer | Meaning |
|---|---|
| `id` | The object that marked content names. |
| `name` | The name as UTF-8. |
| `on`, `locked` | The state by default, and whether the reader of the document should be kept from changing it. |
| `radioGroups` | Indices into `radioGroups` of the whole list. At most one layer of such a group should be on. |
| `entry` | Index of its line in `panel`, or -1 when the file does not show it there. |

`panel` holds the lines of the layer panel from top to bottom. The `parent` of a line is
the index of an earlier one, or -1. Nesting in the panel is for show only: a parent that
is off does not hide its children. A line whose `layer` is `NoLayer` is a label: some
files gather their layers under a text that cannot be switched. `configs` has the names
of the other configurations, whose contents are not read.

`states` returns which layers are on by default, one `bool` per layer.

## Layers that the file does not list

Some programs mark content with layers and leave them out of the catalog's
`/OCProperties`. `layers` therefore looks through the resources of the pages, and of the
form XObjects they draw, at any depth up to `maxLayerDepth`. A layer found there comes
after the listed ones. It is on, not locked and has no line in the panel.

The search runs for files that list layers too. Whether content uses a layer that is
missing from the list can be told only from those same resources. Each object is looked at
once, only dictionaries are read and no content is unpacked. In one measurement on 3,000
plain pages it added 12 ms to the 21 ms for opening the file and reading its page tree.

Resources of patterns, Type 3 fonts and annotations are not searched. `layers(r, pages,
[0, 1])` searches the first two pages alone, and an empty list searches none.

## What a choice of layers shows

A form, an image or an annotation can have an `/OC` entry, and marked content names an
entry of the `/Properties` in its resources. `layerRule` reads such a value, and
`visible(rule, states)` tells whether what it marks shows. `states` has one `bool` per
`LayerId` and is the caller's. `map.states` gives the file's defaults to start from. A layer
beyond its end is off.

Pass the value as the dictionary holds it, not looked up: only the reference tells which
layer is meant. Read a rule once and keep it, as `visible` needs no reader.

| Value | It shows |
|---|---|
| A layer | when the layer is on |
| A membership dictionary with `/OCGs` | as `/P` says: `AnyOn` (also without `/P`), `AllOn`, `AnyOff` or `AllOff` |
| A membership dictionary with `/VE` | as the expression of `/And`, `/Or` and `/Not` says, whatever `/P` says |
| Null, or a membership without any layer | always |

What cannot be used is left out, with a note. When nothing of `/VE` is left, `/P` and
`/OCGs` count, and when nothing is left at all the content always shows. A layer that is
not in the list, because its page was not searched, is left out as well. An expression of
more than `maxLayerDepth` levels raises `PdfLimitError`.

A `LayerRule` is a list of steps. Each looks at one layer, or combines steps before it, and
the last one decides. The steps can be handed on one by one to other code that evaluates
rules, such as the rules of a drawing list.

## What is not applied

A file can ask that layers switch themselves by zoom, or for print and export. An entry
of `/AS` names categories, and a viewer applies that category of `/Usage` to the groups
named in the entry's `/OCGs`, or to every layer when `/OCGs` is absent. These states are
not applied. The note `nkLayerAutomatic` tells that the entry names `View`, `Print`,
`Export`, `Zoom`, `Language` or `User` and one of those groups has it, so a viewer would
change a state that is left alone. `/CreatorInfo` and `/PageElement` never count.
`/Intent` and `/ListMode` are not read.

## Limits and faults

Beyond `maxLayers` layers, `maxLayerDepth` levels of the panel or `maxLayerTextBytes` for all
names together, `layers` raises `PdfLimitError`. The search raises none for its own limits,
`maxLayerSearch` and `maxLayerDepth`. It leaves the rest out with a note.

What is worked around is in the reader's `notes`. A fault in a part written inside another
object has the number of that object. Reading the pages adds the notes of
[the pages](doc-pages.md).

| Note | What is done |
|---|---|
| `nkLayerList` | `/OCProperties` or its `/OCGs` is missing or of the wrong kind, so it lists nothing. |
| `nkLayerGroup` | An entry that is no dictionary, or is written in place, is left out: nothing could refer to it. |
| `nkLayerType` | The layer or membership dictionary is used, although its `/Type` is not `/OCG` or `/OCMD`. |
| `nkLayerName` | A missing name is empty. Unreadable bytes of a name or label became U+FFFD. |
| `nkLayerConfig` | An entry of a configuration of the wrong kind counts as absent, and what is no listed layer is left out of its lists. |
| `nkLayerOrder` | What is neither a listed layer nor an array is left out of the panel, and so is a text that does not start its array. |
| `nkLayerRepeated` | A layer or an array is used where it stands first. This also ends an `/Order` that contains itself. |
| `nkLayerOnAndOff` | A layer in both lists is off. |
| `nkLayerUnlisted` | Layers were found that `/OCProperties` does not list. There is one such note for the file. |
| `nkLayerSearchCut` | The search ended at a limit, or left out a page or form beyond one. |
| `nkLayerRuleWrong` | A part of an `/OC` value that is no listed layer or expression is left out. An unknown `/P` counts as `AnyOn`. |
| `nkLayerRuleLoop` | An expression is left out where it stands within itself. |
| `nkObjectUnreadable` | A layer that is damaged or beyond a limit is left out. |
