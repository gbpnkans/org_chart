# Genogram Layout Algorithm

This document describes the node-ordering and crossing-reduction algorithm
used by `GenogramController` to position family-tree nodes with as few
overlapping lines as possible.

---

## Background

Drawing a hierarchical graph (family tree) without edge crossings is
NP-hard in the general case.  In practice the field converges on the
**Sugiyama framework** (Sugiyama, Tagawa & Toda, 1981) — a multi-phase
pipeline that produces visually clear hierarchical layouts in polynomial
time.  The framework is used in Graphviz, yFiles, OGDF, and most other
production graph-drawing libraries.

---

## The Sugiyama Framework (overview)

```
1. Layer assignment   – assign every node to a generation (row)
2. Crossing minimisation – order nodes within each layer
3. Coordinate assignment – assign x/y to each node
```

`GenogramController` focuses on **phase 2**: ordering nodes within each
generation to minimise crossings of the connecting lines.

---

## Barycenter Heuristic (phase 2)

The core idea is simple:

> For every node in the "free" (child) layer, compute the average
> position of its neighbours in the "fixed" (parent) layer.  Sort nodes
> in the free layer by these averages.

This average is called the **barycenter**.  Sorting by barycenter is
proven to be a good heuristic for crossing minimisation and runs in
O(n log n) per layer.

### Application to genograms

In a genogram, the "edge" connecting a child to its parents is the
vertical line that descends from the midpoint of the parents' marriage
bar.  The marriage-bar midpoint **is** the barycenter for that child:

```
barycenter(child) = (father.x + mother.x) / 2
```

Children who share the same two parents have the same barycenter and
are therefore kept together as a **sibling group** — the primary sort
key in `sortChildrenBySiblingGroups`.

Within a sibling group a secondary sort (`_compareBySpousePos`) uses
the position of each child's **external spouse** (a spouse from another
family) as a tiebreaker.  A child whose spouse is to the left is placed
to the left of the group, shortening the marriage bar to that spouse and
preventing it from crossing siblings or their parent-child lines.

---

## Sibling Connectivity Ordering (every generation)

The barycenter tiebreaker `_compareBySpousePos` only examines a node's
**direct** spouses.  When the cross-family marriage is at a deeper
generation (grandchild A marries grandchild B), sorting their parents
(Son A and Son B) by their own spouses gives a neutral result — both use
`referencePos` and their order is unchanged.  Son C can end up between
Son A and Son B, causing the grandchild marriage bar to span Son C's
entire subtree.

`_orderSiblingsByConnectivity` fixes this by applying the same greedy
nearest-neighbour algorithm to **every set of siblings**, not just to
top-level roots:

1. For each sibling, collect its **blood-descendant** ID set (children,
   grandchildren, … following child edges only, never spouse edges).
2. Count cross-sibling marriage connections between every pair of
   blood-descendant sets.
3. Use greedy nearest-neighbour to order siblings so those with
   cross-connections are placed adjacent.

The result: Son A and Son B end up next to each other regardless of how
deep the connecting marriage is, so the marriage bar spans only the gap
between their subtrees rather than crossing Son C.

---

## Alternating Sweeps

A single top-down pass cannot achieve the best ordering because when
Family A's children are being sorted, Family B (which A's children may
marry into) has not been laid out yet.  This is the classic
chicken-and-egg problem in Sugiyama crossing minimisation.

The standard solution is **alternating sweeps** (Gansner et al., 1993):

```
Pass 1  top → bottom   (parents fixed, children sorted)
Pass 2  top → bottom   (same, but now using positions from Pass 1)
  ...
```

`GenogramController.calculatePosition` runs exactly **two passes**
(`_runLayoutPass()` is called twice):

| Pass | What spouse positions are available | Effect |
|------|-------------------------------------|--------|
| 1 | Only spouses laid out earlier in the same pass | Initial ordering; cross-family spouses approximated by parent-couple centre |
| 2 | All nodes (positions from Pass 1) | Accurate tiebreaker; children with cross-family spouses move to the correct edge of their sibling group |

Two passes are sufficient for typical family trees.  A third pass
rarely produces visible improvement.

---

## Root Ordering

When a genogram has multiple root couples (independent family lines),
the order in which they are placed from left to right also affects
crossings.  The marriage bar connecting a grandchild of Family A to a
grandchild of Family B will be shorter if A and B are placed adjacent
to each other.

`_orderRootsByConnectivity` uses a **greedy nearest-neighbour** approach:

1. Pre-compute which people belong to each root family (BFS over
   parent-child and spouse edges).
2. Start with the first root.
3. At each step, pick the unplaced root with the most marriage
   connections to any already-placed root.
4. Repeat until all roots are placed.

This is equivalent to solving the Travelling Salesman Problem on a
small graph — the greedy heuristic is practical and fast for the
typical number of root families.

---

## Code Map

| Symbol | File | Role |
|--------|------|------|
| `calculatePosition` | `genogram_controller.dart` | Entry point; clears caches and calls `_runLayoutPass` twice |
| `_runLayoutPass` | `genogram_controller.dart` | One complete top-down layout sweep (former body of `calculatePosition`) |
| `sortChildrenBySiblingGroups` | `genogram_controller.dart` | Orders siblings: primary key = mother position (barycenter), secondary = external spouse position |
| `_compareBySpousePos` | `genogram_controller.dart` | Spouse-position tiebreaker; falls back to `referencePos` when no spouse is positioned yet |
| `_averageExternalSpousePos` | `genogram_controller.dart` | Returns average x (or y for leftToRight) of already-placed spouses |
| `_orderSiblingsByConnectivity` | `genogram_controller.dart` | Greedy sibling ordering by blood-descendant cross-marriages; applied at every generation |
| `_collectBloodDescendantIds` | `genogram_controller.dart` | BFS via child edges only to get blood-descendant ID set for one sibling |
| `_orderRootsByConnectivity` | `genogram_controller.dart` | Greedy root ordering to minimise cross-family marriage bar length |
| `_getFamilyMembers` | `genogram_controller.dart` | BFS (children + spouses) to collect all people reachable from a root |

---

## References

- Sugiyama, K., Tagawa, S., & Toda, M. (1981).  *Methods for Visual
  Understanding of Hierarchical System Structures.*  IEEE Transactions on
  Systems, Man, and Cybernetics, 11(2), 109–125.

- Gansner, E. R., Koutsofios, E., North, S. C., & Vo, K.-P. (1993).
  *A Technique for Drawing Directed Graphs.*  IEEE Transactions on
  Software Engineering, 19(3), 214–230.
  [PDF](https://www.graphviz.org/documentation/TSE93.pdf)

- Eades, P., & Wormald, N. C. (1994).  *Edge Crossings in Drawings of
  Bipartite Graphs.*  Algorithmica, 11(4), 379–403.

- Healy, P., & Nikolov, N. S. (2013).  *Hierarchical Drawing Algorithms.*
  In Tamassia, R. (Ed.), *Handbook of Graph Drawing and Visualization.*
  Chapman and Hall / CRC.
  [Chapter PDF](https://cs.brown.edu/people/rtamassi/gdhandbook/chapters/hierarchical.pdf)
