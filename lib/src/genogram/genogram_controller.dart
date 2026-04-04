import 'dart:math';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:org_chart/src/common/node.dart';
import 'package:org_chart/src/base/base_controller.dart';
import 'package:org_chart/src/genogram/genogram_constants.dart';

/// Controller responsible for managing and laying out genogram (family tree) charts
///
/// A genogram is a visual representation of a family tree that displays detailed data on relationships
/// and medical history across generations. This controller handles:
/// - Node positioning and layout algorithms
/// - Parent-child relationship tracking
/// - Spouse relationship management
/// - Gender-based node positioning
/// - Multi-generational hierarchy visualization
///
/// ## Crossing-Reduction Algorithm
///
/// Node ordering within each generation follows the **Sugiyama barycenter
/// heuristic** (Sugiyama, Tagawa & Toda, 1981).  The key idea: for every node
/// in a "free" layer, compute the average position of its neighbours in the
/// already-fixed layer and sort nodes by that value.  This minimises the number
/// of edge crossings between adjacent layers.
///
/// For a genogram the layers are generations and the edges are
/// parent → child connectors.  The barycenter of a child is the midpoint of
/// its parents' marriage bar (average of father-x and mother-x).  Children
/// with the same couple as parents therefore share the same barycenter and are
/// kept together as a sibling group, which is the primary sort key.
///
/// To handle **cross-family marriages** (e.g. a child of Family A marries a
/// child of Family B), a second layout pass is performed after the first:
/// 1. **Pass 1** – top-down barycenter sort; cross-family spouses may not be
///    positioned yet, so their influence is approximated by the parent-couple
///    centre (referencePos).
/// 2. **Pass 2** – same algorithm, but now every node has a concrete position
///    from Pass 1.  The barycenter comparison for the sibling-ordering tiebreaker
///    (`_compareBySpousePos`) uses actual spouse positions, so children whose
///    spouses belong to an adjacent family are correctly placed at the edge of
///    their sibling group facing that family.
///
/// This two-sweep approach corresponds to the "downward sweep + upward sweep"
/// alternation recommended in the Sugiyama framework and implemented in
/// production libraries such as Graphviz (Gansner et al., 1993) and OGDF.
///
/// ### References
/// - Sugiyama, K., Tagawa, S., & Toda, M. (1981). *Methods for Visual
///   Understanding of Hierarchical System Structures*. IEEE TSMC 11(2).
/// - Gansner, E. R., Koutsofios, E., North, S. C., & Vo, K. P. (1993).
///   *A Technique for Drawing Directed Graphs*. IEEE TSE 19(3).
/// - Healy, P. & Nikolov, N. S. (2013). *Hierarchical Drawing Algorithms*.
///   In Tamassia (Ed.), Handbook of Graph Drawing and Visualization.
class GenogramController<E> extends BaseGraphController<E> {
  /// Function to extract the father's ID from an item
  /// Returns null if the item has no father (root node)
  String? Function(E data) fatherProvider;

  /// Function to extract the mother's ID from an item
  /// Returns null if the item has no mother (root node)
  String? Function(E data) motherProvider;

  /// Function to extract a list of spouse IDs from an item
  /// Returns an empty list if the item has no spouses
  List<String>? Function(E data) spousesProvider;

  /// Optional function to extract a list of additional parent IDs from an item
  /// Use this to represent step parents, adoptive parents, or other parental relationships
  /// beyond the primary father and mother. Returns null or empty list if not applicable.
  List<String>? Function(E data)? additionalParentsProvider;

  /// Function to determine the gender of an item
  /// - 0 represents male
  /// - 1 represents female
  /// Used for correct positioning in family groups and relationship visualization
  int Function(E data) genderProvider;

  /// Cache for getParents method to improve performance
  final Map<String, List<Node<E>>> _parentsCache = {};

  /// Cache for getSpouseList method to improve performance
  final Map<String, List<Node<E>>> _spousesCache = {};

  /// Cache for generation level calculations
  final Map<String, int> _levelCache = {};

  /// Cache for blood-descendant ID sets (populated during layout)
  final Map<String, Set<String>> _bloodDescCache = {};

  /// Spacing between spouses in a couple group
  late double spouseSpacing;

  /// Creates a genogram controller with the specified parameters
  ///
  /// [items]: List of data items to display in the genogram
  /// [boxSize]: Size of each node box (default: 150x150)
  /// [spacing]: Horizontal spacing between adjacent nodes (default: 30)
  /// [runSpacing]: Vertical spacing between generations (default: 60)
  /// [idProvider]: Function to extract a unique identifier from each data item
  /// [fatherProvider]: Function to extract the father's ID from a data item
  /// [motherProvider]: Function to extract the mother's ID from a data item
  /// [spousesProvider]: Function to extract spouse IDs from a data item
  /// [additionalParentsProvider]: Optional function to extract additional parent IDs (e.g. step parents)
  /// [genderProvider]: Function to determine gender (0=male, 1=female) of a data item
  /// [orientation]: Initial layout orientation (default: topToBottom)
  GenogramController({
    required super.items,
    super.boxSize = GenogramConstants.defaultBoxSize,
    super.spacing = GenogramConstants.defaultSpacing,
    super.runSpacing = GenogramConstants.defaultRunSpacing,
    super.orientation = GraphOrientation.topToBottom,
    required super.idProvider,
    required this.fatherProvider,
    required this.motherProvider,
    required this.spousesProvider,
    required this.genderProvider,
    double? spouseSpacing,
    this.additionalParentsProvider,
  }) {
    this.spouseSpacing = spouseSpacing ?? spacing;
    // Calculate initial positions after construction
    calculatePosition();
  }

  @override
  Size getSize({Size size = const Size(0, 0)}) {
    for (Node<E> node in nodes) {
      size = Size(
        size.width > node.position.dx + boxSize.width
            ? size.width
            : node.position.dx + boxSize.width,
        size.height > node.position.dy + boxSize.height
            ? size.height
            : node.position.dy + boxSize.height,
      );
    }
    return size;
  }

  /// Clears all internal caches
  void _clearCaches() {
    _parentsCache.clear();
    _spousesCache.clear();
    _levelCache.clear();
    _bloodDescCache.clear();
  }

  @override
  void replaceAll(List<E> items,
      {bool recalculatePosition = true, bool centerGraph = false}) {
    _clearCaches();
    super.replaceAll(items,
        recalculatePosition: recalculatePosition, centerGraph: centerGraph);
  }

  /// Identifies the root nodes of the genogram
  ///
  /// Root nodes are those without any parent (father or mother),
  /// representing the oldest generation in the genogram.
  /// These nodes will be placed at the top/left depending on orientation.
  @override
  List<Node<E>> get roots => nodes
      .where((node) =>
          fatherProvider(node.data) == null &&
          motherProvider(node.data) == null &&
          (additionalParentsProvider == null ||
              (additionalParentsProvider!(node.data)?.isEmpty ?? true)))
      .toList();

  /// Convenience method to check if a data item represents a male
  /// Returns true if the gender code is 0
  bool isMale(E data) => genderProvider(data) == 0;

  /// Convenience method to check if a data item represents a female
  /// Returns true if the gender code is 1
  bool isFemale(E data) => genderProvider(data) == 1;

  /// Retrieves all children nodes for a given list of parent nodes
  ///
  /// This function finds all individuals whose father or mother ID
  /// matches any ID in the provided parent node list.
  ///
  /// [nodes]: List of potential parent nodes to find children for
  /// Returns a list of nodes representing the children of any parent in the input list
  List<Node<E>> getChildren(List<Node<E>> nodes) {
    // Extract IDs from the parent nodes
    final nodeIds = nodes.map((e) => idProvider(e.data));

    // Return all nodes whose father, mother, or additional parent ID matches any parent ID
    return this
        .nodes
        .where((element) =>
            nodeIds.contains(fatherProvider(element.data)) ||
            nodeIds.contains(motherProvider(element.data)) ||
            (additionalParentsProvider != null &&
                (additionalParentsProvider!(element.data)
                        ?.any(nodeIds.contains) ??
                    false)))
        .toList();
  }

  /// Retrieves the parent nodes for a given child node
  ///
  /// This function finds the father and mother nodes of a specific individual.
  /// Results are cached for performance.
  ///
  /// [node]: Child node to find parents for
  /// Returns a list of nodes containing the father and/or mother nodes (0-2 items)
  List<Node<E>> getParents(Node<E> node) {
    final String nodeId = idProvider(node.data);

    // Return cached result if available
    if (_parentsCache.containsKey(nodeId)) {
      return _parentsCache[nodeId]!;
    }

    // Extract the father, mother, and additional parent IDs from the child data
    final fatherId = fatherProvider(node.data);
    final motherId = motherProvider(node.data);
    final additionalIds = additionalParentsProvider?.call(node.data) ?? [];

    // Find nodes that match father, mother, or any additional parent ID
    final result = nodes
        .where((element) =>
            idProvider(element.data) == fatherId ||
            idProvider(element.data) == motherId ||
            additionalIds.contains(idProvider(element.data)))
        .toList();

    // Cache the result for future calls
    _parentsCache[nodeId] = result;

    return result;
  }

  /// Retrieves all spouse nodes for a given data item
  ///
  /// This function finds all individuals who are married to the specified person,
  /// whether the relationship is stored on this person or on their spouse.
  /// Results are cached for performance.
  ///
  /// [data]: Data item to find spouses for
  /// Returns a list of nodes representing the spouses of the input data
  List<Node<E>> getSpouseList(E data) {
    // Get the unique ID of this person
    final String personId = idProvider(data);

    // Return cached result if available
    if (_spousesCache.containsKey(personId)) {
      return _spousesCache[personId]!;
    }

    // Use a linked map to preserve insertion order while deduplicating.
    // Order matters: the first spouse in spousesProvider is placed to the LEFT
    // of the husband when there are two or more spouses (symmetric layout).
    final Map<String, Node<E>> spouseMap = {};

    // Method 1: Direct — iterate spouseIds in their declared order
    final spouseIds = spousesProvider(data) ?? [];
    for (final spouseId in spouseIds) {
      final node =
          nodes.where((n) => idProvider(n.data) == spouseId).firstOrNull;
      if (node != null) spouseMap[spouseId] = node;
    }

    // Method 2: Reverse lookup — add spouses not declared on this person
    for (final potentialSpouse in nodes) {
      final potentialId = idProvider(potentialSpouse.data);
      if (potentialId == personId) continue;
      final otherSpouseIds = spousesProvider(potentialSpouse.data) ?? [];
      if (otherSpouseIds.contains(personId) &&
          !spouseMap.containsKey(potentialId)) {
        spouseMap[potentialId] = potentialSpouse;
      }
    }

    // Cache the result for future calls
    final result = spouseMap.values.toList();
    _spousesCache[personId] = result;

    return result;
  }

  /// Returns the generation level (depth) of a node in the genogram
  ///
  /// Level is 1 for individuals with no parents, and increases by 1 for each
  /// generation based on the deepest parent chain.
  int getLevel(Node<E> node) {
    final String nodeId = idProvider(node.data);

    if (_levelCache.containsKey(nodeId)) {
      return _levelCache[nodeId]!;
    }

    int level = 1;
    final String? fatherId = fatherProvider(node.data);
    final String? motherId = motherProvider(node.data);
    final List<String> additionalIds =
        additionalParentsProvider?.call(node.data) ?? [];

    int fatherLevel = 0;
    int motherLevel = 0;
    int maxAdditionalLevel = 0;

    if (fatherId != null) {
      try {
        final fatherNode =
            nodes.firstWhere((n) => idProvider(n.data) == fatherId);
        fatherLevel = getLevel(fatherNode);
      } catch (_) {
        fatherLevel = 0;
      }
    }

    if (motherId != null) {
      try {
        final motherNode =
            nodes.firstWhere((n) => idProvider(n.data) == motherId);
        motherLevel = getLevel(motherNode);
      } catch (_) {
        motherLevel = 0;
      }
    }

    for (final additionalId in additionalIds) {
      try {
        final additionalNode =
            nodes.firstWhere((n) => idProvider(n.data) == additionalId);
        maxAdditionalLevel = max(maxAdditionalLevel, getLevel(additionalNode));
      } catch (_) {}
    }

    if (fatherLevel > 0 || motherLevel > 0 || maxAdditionalLevel > 0) {
      level = 1 + max(max(fatherLevel, motherLevel), maxAdditionalLevel);
    }

    _levelCache[nodeId] = level;
    return level;
  }

  // ---------------------------------------------------------------------------
  // Core layout
  // ---------------------------------------------------------------------------

  /// Calculates the positions of all nodes in the genogram.
  ///
  /// Runs two layout passes using the Sugiyama barycenter heuristic:
  ///
  /// * **Pass 1** – Top-down traversal.  Children are ordered by the midpoint
  ///   of their parents' marriage bar.  Cross-family spouses that have not yet
  ///   been placed are approximated by the current couple's centre position.
  ///
  /// * **Pass 2** – Same traversal, but every node now carries a concrete
  ///   position from Pass 1.  The tiebreaker sort (`_compareBySpousePos`)
  ///   can therefore use actual spouse x-coordinates to place children whose
  ///   spouses belong to an adjacent family at the correct edge of their
  ///   sibling group, minimising crossing marriage bars.
  ///
  /// This two-sweep approach is the standard practice in the Sugiyama
  /// framework (see class-level documentation for references).
  ///
  /// [center]: Whether to centre the graph after layout (default: true)
  @override
  void calculatePosition({bool center = true}) {
    _clearCaches();

    // Pass 1: establish initial positions.
    _runLayoutPass();

    // Pass 2: use Pass-1 positions to improve sibling order for cross-family
    // marriages, reducing inter-family line crossings.
    _runLayoutPass();

    setState?.call(() {});
    if (center) {
      centerGraph?.call();
    }
  }

  /// Executes one complete top-down layout sweep over all nodes.
  ///
  /// Called twice by [calculatePosition].  On the second call every node
  /// already carries a position from the first pass, which enables the
  /// barycenter tiebreaker to use real spouse coordinates instead of the
  /// parent-couple centre approximation.
  void _runLayoutPass() {
    // Track nodes that have been positioned to avoid duplicates
    final Set<Node<E>> laidOut = <Node<E>>{};

    // For each level (generation), track the rightmost edge (or bottommost
    // edge for leftToRight) to prevent overlaps.
    final Map<int, double> levelEdges = {};

    // Minimum position to ensure nothing goes negative
    final double minPos = spacing * 2;

    // -------------------------------------------------------------------------
    // Helper: children of a couple group
    // -------------------------------------------------------------------------
    List<Node<E>> getChildrenForGroup(List<Node<E>> parents) {
      final parentIds = parents.map((p) => idProvider(p.data)).toSet();
      return nodes
          .where((child) =>
              parentIds.contains(fatherProvider(child.data)) ||
              parentIds.contains(motherProvider(child.data)) ||
              (additionalParentsProvider != null &&
                  (additionalParentsProvider!(child.data)
                          ?.any(parentIds.contains) ??
                      false)))
          .toList();
    }

    // -------------------------------------------------------------------------
    // Core recursive layout function
    // -------------------------------------------------------------------------

    /// Recursively positions [node], its spouses, and all descendants.
    ///
    /// Returns the total width (topToBottom) or height (leftToRight) consumed
    /// by this family subtree.
    double layoutFamily(Node<E> node, double x, double y, int level) {
      final double generationStep = orientation == GraphOrientation.topToBottom
          ? boxSize.height + runSpacing
          : boxSize.width + runSpacing;

      // Ensure starting position is never less than minimum
      if (orientation == GraphOrientation.topToBottom) {
        x = max(x, minPos);
      } else {
        y = max(y, minPos);
      }

      // Skip if this node has already been positioned
      if (laidOut.contains(node)) {
        return 0;
      }

      // Build the couple group (husband + wife/wives, or a single individual)
      final List<Node<E>> coupleGroup = <Node<E>>[];

      if (isMale(node.data)) {
        coupleGroup.add(node);
        laidOut.add(node);

        final List<Node<E>> spouses = getSpouseList(node.data);

        // Remove spouses from laidOut so they can be repositioned with this
        // husband (handles the case where a woman was processed earlier).
        for (final spouse in spouses) {
          laidOut.remove(spouse);
        }

        // With 2+ spouses: symmetric layout — Wife1 — Husband — Wife2 — ...
        if (spouses.length >= 2) {
          coupleGroup.insert(0, spouses.first); // first wife to the LEFT
          laidOut.add(spouses.first);
          coupleGroup.addAll(spouses.sublist(1)); // remaining wives to RIGHT
          laidOut.addAll(spouses.sublist(1));
        } else {
          coupleGroup.addAll(spouses);
          laidOut.addAll(spouses);
        }
      } else {
        // For a female node: skip if she will later be positioned with her
        // husband (avoids double-positioning).
        final bool willBeSpouseOfLaterMale = nodes
            .where((n) => !laidOut.contains(n))
            .where((n) => isMale(n.data))
            .any((n) {
          final spouseIds = spousesProvider(n.data) ?? [];
          return spouseIds.contains(idProvider(node.data));
        });

        if (!willBeSpouseOfLaterMale) {
          coupleGroup.add(node);
          laidOut.add(node);
        }
      }

      if (coupleGroup.isEmpty) {
        return 0;
      }

      // Align couple generation based on the deepest ancestry within the group
      final int groupLevel = coupleGroup
          .map(getLevel)
          .fold<int>(1, (current, next) => max(current, next));
      final int desiredLevel = max(level + 1, groupLevel);
      if (desiredLevel > level + 1) {
        final double levelShift = (desiredLevel - (level + 1)) * generationStep;
        if (orientation == GraphOrientation.topToBottom) {
          y += levelShift;
        } else {
          x += levelShift;
        }
        level = desiredLevel - 1;
      }

      // Check if we need to push right/down to avoid overlapping existing nodes
      if (levelEdges.containsKey(level)) {
        if (orientation == GraphOrientation.topToBottom) {
          x = max(x, levelEdges[level]! + spacing);
        } else {
          y = max(y, levelEdges[level]! + spacing);
        }
      } else {
        levelEdges[level] = orientation == GraphOrientation.topToBottom ? x : y;
      }

      // Size of the couple group along the sibling axis
      final int groupCount = coupleGroup.length;
      final double groupSpacing = groupCount > 1 ? spouseSpacing : spacing;
      final double groupSize = groupCount *
              (orientation == GraphOrientation.topToBottom
                  ? boxSize.width
                  : boxSize.height) +
          (groupCount - 1) * groupSpacing;

      // Position each person in the couple group
      for (int i = 0; i < groupCount; i++) {
        final double offset = i *
            (orientation == GraphOrientation.topToBottom
                ? boxSize.width + groupSpacing
                : boxSize.height + groupSpacing);

        if (orientation == GraphOrientation.topToBottom) {
          coupleGroup[i].position = Offset(x + offset, y);
        } else {
          coupleGroup[i].position = Offset(x, y + offset);
        }
      }

      // ------------------------------------------------------------------
      // Barycenter-based sibling ordering (Sugiyama heuristic)
      //
      // referencePos is the centre of this couple group along the sibling
      // axis.  It serves as the "neutral" barycenter for children that have
      // no cross-family spouse positions available yet (Pass 1).  In Pass 2
      // actual spouse positions replace this approximation.
      // ------------------------------------------------------------------
      final double referencePos = orientation == GraphOrientation.topToBottom
          ? coupleGroup
                  .fold(0.0, (s, n) => s + n.position.dx + boxSize.width / 2) /
              coupleGroup.length
          : coupleGroup
                  .fold(0.0, (s, n) => s + n.position.dy + boxSize.height / 2) /
              coupleGroup.length;

      List<Node<E>> children = getChildrenForGroup(coupleGroup)
          .where((child) => !laidOut.contains(child))
          .toList();

      sortChildrenBySiblingGroups(children, coupleGroup,
          referencePos: referencePos);

      // Apply connectivity-based sibling ordering: reorder children so that
      // those whose descendant subtrees share cross-sibling marriages are placed
      // adjacent, eliminating the "family crossing other families" pattern.
      // This is the same greedy nearest-neighbour used for root ordering, but
      // applied recursively at every generation level.
      children = _orderSiblingsByConnectivity(children);

      if (children.isEmpty) {
        levelEdges[level] = orientation == GraphOrientation.topToBottom
            ? x + groupSize
            : y + groupSize;
        return groupSize;
      }

      final double childDistance = generationStep;

      final double childrenX =
          orientation == GraphOrientation.topToBottom ? x : x + childDistance;
      final double childrenY =
          orientation == GraphOrientation.topToBottom ? y + childDistance : y;

      double childrenTotalSize = 0;
      double childPos =
          orientation == GraphOrientation.topToBottom ? childrenX : childrenY;

      for (final child in children) {
        final double subtreeSize = orientation == GraphOrientation.topToBottom
            ? layoutFamily(child, childPos, childrenY, level + 1)
            : layoutFamily(child, childrenX, childPos, level + 1);

        childrenTotalSize += subtreeSize;
        childPos += subtreeSize + spacing * 1.5;
      }

      // Remove the extra gap appended after the last child
      final double trueChildrenSize =
          children.isNotEmpty ? childrenTotalSize - spacing * 0.5 : 0;

      // Centre the couple group above its children
      final double parentCenter, childrenCenter;
      if (orientation == GraphOrientation.topToBottom) {
        parentCenter = x + groupSize / 2;
        childrenCenter = x + trueChildrenSize / 2;
      } else {
        parentCenter = y + groupSize / 2;
        childrenCenter = y + trueChildrenSize / 2;
      }
      final double shift = childrenCenter - parentCenter;

      if (children.isNotEmpty && trueChildrenSize > groupSize) {
        for (final parent in coupleGroup) {
          if (orientation == GraphOrientation.topToBottom) {
            parent.position =
                Offset(parent.position.dx + shift, parent.position.dy);
          } else {
            parent.position =
                Offset(parent.position.dx, parent.position.dy + shift);
          }
        }
      }

      final totalSize = max(groupSize, trueChildrenSize);
      levelEdges[level] = orientation == GraphOrientation.topToBottom
          ? x + totalSize
          : y + totalSize;

      return totalSize;
    }

    // -------------------------------------------------------------------------
    // Root ordering: place connected families adjacent to each other
    // -------------------------------------------------------------------------

    // Sort roots male-first / alphabetical as the base order, then reorder so
    // that families connected by marriage are placed adjacent to each other.
    List<Node<E>> sortedRoots = [...roots];
    sortedRoots.sort((a, b) {
      if (isMale(a.data) && !isMale(b.data)) return -1;
      if (!isMale(a.data) && isMale(b.data)) return 1;
      return idProvider(a.data).compareTo(idProvider(b.data));
    });
    sortedRoots = _orderRootsByConnectivity(sortedRoots);

    double currentPos = minPos;

    for (final root in sortedRoots) {
      if (laidOut.contains(root)) continue;

      final double subtreeSize = orientation == GraphOrientation.topToBottom
          ? layoutFamily(root, currentPos, 0, 0)
          : layoutFamily(root, 0, currentPos, 0);

      currentPos += subtreeSize + spacing * 3;
    }
  }

  // ---------------------------------------------------------------------------
  // Sibling ordering — Sugiyama barycenter heuristic
  // ---------------------------------------------------------------------------

  /// Orders [children] within a generation to minimise edge crossings.
  ///
  /// ## Algorithm
  ///
  /// Primary sort key — **marriage-bar barycenter** (Sugiyama 1981):
  /// children are grouped by their mother (i.e. by the couple whose
  /// marriage bar they descend from) and those groups are ordered by the
  /// mother's left-to-right position within the couple group.  All children
  /// descending from the leftmost couple appear before those from the next
  /// couple, and so on.  This is equivalent to sorting by the x-midpoint of
  /// the parent marriage bar, which is the barycenter for children with two
  /// parents.
  ///
  /// Secondary sort key — **spouse-position tiebreaker**
  /// (`_compareBySpousePos`): within the same sibling group, children whose
  /// external spouses (from other families) are already positioned to the
  /// left come first, pulling them to the left edge of their sibling block.
  /// On Pass 1 this falls back to `referencePos` (the couple centre) when
  /// no spouse position is available yet.  On Pass 2 actual coordinates are
  /// used, correctly placing children with cross-family marriages at the
  /// edge facing that family.
  ///
  /// [children]: List of child nodes to sort (mutated in place).
  /// [coupleGroup]: Parent nodes forming the family unit.
  /// [referencePos]: Centre of the couple group along the sibling axis;
  ///   used as the barycenter approximation for children whose external
  ///   spouses have not been positioned yet.
  void sortChildrenBySiblingGroups(
      List<Node<E>> children, List<Node<E>> coupleGroup,
      {double referencePos = 0}) {
    children.sort((a, b) {
      // Identify the husband in the couple group (if any)
      final Node<E>? husband =
          coupleGroup.where((node) => isMale(node.data)).firstOrNull;

      if (husband != null) {
        final String husbandId = idProvider(husband.data);

        // Order wives by actual position (barycenter of the couple group).
        // Using real positions rather than list indices is more robust after
        // couple-group centering shifts.
        final List<Node<E>> wives = coupleGroup
            .where((node) => !isMale(node.data))
            .toList()
          ..sort((w1, w2) => w1.position.dx.compareTo(w2.position.dx));
        final List<String> spouseIds =
            wives.map((node) => idProvider(node.data)).toList();

        final bool aIsHusbandChild = fatherProvider(a.data) == husbandId;
        final bool bIsHusbandChild = fatherProvider(b.data) == husbandId;

        if (aIsHusbandChild && bIsHusbandChild) {
          // Both are the husband's children — group by mother (barycenter)
          final String? aMotherId = motherProvider(a.data);
          final String? bMotherId = motherProvider(b.data);

          // Children without a recorded mother come first (fewer connections)
          if (aMotherId == null && bMotherId != null) return -1;
          if (aMotherId != null && bMotherId == null) return 1;
          if (aMotherId == null && bMotherId == null) {
            return _compareBySpousePos(a, b, referencePos);
          }

          // Sort sibling groups by the mother's left-to-right position
          final int aMotherIndex = spouseIds.indexOf(aMotherId!);
          final int bMotherIndex = spouseIds.indexOf(bMotherId!);

          if (aMotherIndex != -1 && bMotherIndex != -1) {
            if (aMotherIndex != bMotherIndex) return aMotherIndex - bMotherIndex;
            // Same mother → spouse-position tiebreaker
            return _compareBySpousePos(a, b, referencePos);
          }

          if (aMotherIndex != -1) return -1;
          if (bMotherIndex != -1) return 1;

          return _compareBySpousePos(a, b, referencePos);
        }

        // Only one is the husband's child — husband's child comes first
        if (aIsHusbandChild && !bIsHusbandChild) return -1;
        if (!aIsHusbandChild && bIsHusbandChild) return 1;
      }

      // Default fallback: group by parent pair, then spouse-position tiebreaker
      final aFather = fatherProvider(a.data);
      final bFather = fatherProvider(b.data);
      final aMother = motherProvider(a.data);
      final bMother = motherProvider(b.data);

      final aCombo = '${aFather ?? ""}:${aMother ?? ""}';
      final bCombo = '${bFather ?? ""}:${bMother ?? ""}';
      final comboResult = aCombo.compareTo(bCombo);
      if (comboResult != 0) return comboResult;

      return _compareBySpousePos(a, b, referencePos);
    });
  }

  /// Spouse-position tiebreaker for sibling ordering.
  ///
  /// Compares two siblings by the average position of their already-placed
  /// external spouses along the sibling axis (x for topToBottom, y for
  /// leftToRight).  Siblings whose spouses are further left receive a lower
  /// sort key and are placed further left in their sibling group, which
  /// shortens the marriage bar and reduces crossings with parent-child lines
  /// from other families.
  ///
  /// When a sibling has no positioned external spouse (common on Pass 1),
  /// [referencePos] — the couple centre — is used as a neutral barycenter
  /// approximation so that unconnected siblings remain near the middle rather
  /// than being forced to one edge.
  int _compareBySpousePos(Node<E> a, Node<E> b, double referencePos) {
    final double? aPos = _averageExternalSpousePos(a);
    final double? bPos = _averageExternalSpousePos(b);
    // Fall back to referencePos so nodes with no external spouse stay central.
    final double aKey = aPos ?? referencePos;
    final double bKey = bPos ?? referencePos;
    return aKey.compareTo(bKey);
  }

  /// Returns the average sibling-axis position of [node]'s spouses that have
  /// already been placed (position > 0 along the relevant axis).
  ///
  /// Returns `null` if no spouses have been positioned yet.
  ///
  /// Uses the x-axis for [GraphOrientation.topToBottom] layouts and the
  /// y-axis for [GraphOrientation.leftToRight] layouts, since those are the
  /// respective sibling axes.
  double? _averageExternalSpousePos(Node<E> node) {
    final bool ttb = orientation == GraphOrientation.topToBottom;
    final List<double> values = getSpouseList(node.data)
        .where((s) => ttb ? s.position.dx > 0 : s.position.dy > 0)
        .map((s) => ttb ? s.position.dx : s.position.dy)
        .toList();
    if (values.isEmpty) return null;
    return values.reduce((a, b) => a + b) / values.length;
  }

  // ---------------------------------------------------------------------------
  // Sibling connectivity ordering (applied at every generation)
  // ---------------------------------------------------------------------------

  /// Orders a list of siblings (children of the same couple) so that those
  /// whose **descendant subtrees** share cross-sibling marriage connections are
  /// placed adjacent, eliminating the "one family's lines crossing another
  /// family's space" pattern.
  ///
  /// ## Why this is needed
  ///
  /// The barycenter heuristic in [sortChildrenBySiblingGroups] and
  /// `_compareBySpousePos` only considers a node's **direct** spouses.  When
  /// the cross-family marriage is at a deeper generation (e.g. a grandchild of
  /// Son A marries a grandchild of Son B), sorting Son A vs Son B by their
  /// own spouses gives a neutral (unchanged) result — Son A's wife and Son B's
  /// wife are both internal to the family and provide no signal.  Son A and
  /// Son B therefore remain in whatever arbitrary order the API returned them,
  /// and Son C may end up between them, causing the grandchild marriage bar to
  /// span the full width of Son C's family.
  ///
  /// ## Algorithm
  ///
  /// This is the same greedy nearest-neighbour algorithm used by
  /// [_orderRootsByConnectivity], but applied to **sibling subtrees** at
  /// every generation rather than only to top-level root families.
  ///
  /// 1. For each sibling, collect its *blood-descendant* IDs (via child edges
  ///    only — spouses who joined via marriage are excluded so that marriages
  ///    between the two groups are counted exactly once).
  /// 2. Count the number of spouse connections between every pair of sibling
  ///    blood-descendant sets.
  /// 3. Start with the first sibling (preserving the primary-sort order from
  ///    [sortChildrenBySiblingGroups]).
  /// 4. At each step, pick the unplaced sibling with the most connections to
  ///    any already-placed sibling.  Ties are broken by the original index
  ///    (stable).
  /// 5. Siblings with no cross connections are appended in their original order.
  ///
  /// Result: siblings whose subtrees share marriages end up adjacent, so the
  /// connecting marriage bar spans only the gap between the two subtrees rather
  /// than crossing intervening siblings.
  List<Node<E>> _orderSiblingsByConnectivity(List<Node<E>> siblings) {
    if (siblings.length <= 2) return siblings; // trivial, nothing to reorder

    // Pre-compute blood-descendant sets (cached across comparisons)
    final List<Set<String>> descSets = siblings
        .map((s) => _collectBloodDescendantIds(s))
        .toList();

    // Count spouse connections from setA members to setB members
    int connectionsBetween(Set<String> setA, Set<String> setB) {
      int count = 0;
      for (final id in setA) {
        final n = nodes.where((n) => idProvider(n.data) == id).firstOrNull;
        if (n == null) continue;
        count +=
            (spousesProvider(n.data) ?? []).where(setB.contains).length;
      }
      return count;
    }

    // Greedy nearest-neighbour
    final List<int> ordered = [0];
    final Set<int> placed = {0};
    final List<int> remaining =
        List.generate(siblings.length - 1, (i) => i + 1);

    while (remaining.isNotEmpty) {
      int bestScore = -1;
      int bestIdx = 0;

      for (int i = 0; i < remaining.length; i++) {
        int score = 0;
        for (final p in placed) {
          score += connectionsBetween(descSets[p], descSets[remaining[i]]);
        }
        if (score > bestScore) {
          bestScore = score;
          bestIdx = i;
        }
      }

      ordered.add(remaining[bestIdx]);
      placed.add(remaining[bestIdx]);
      remaining.removeAt(bestIdx);
    }

    return ordered.map((i) => siblings[i]).toList();
  }

  /// Returns the IDs of all blood descendants of [node]: the node itself plus
  /// all nodes reachable via parent→child edges (NOT spouse edges).
  ///
  /// Spouse edges are excluded so that cross-family marriages counted in
  /// [_orderSiblingsByConnectivity] are attributed to exactly one side —
  /// avoiding double-counting when the same marriage appears in both subtrees.
  ///
  /// Results are cached in [_bloodDescCache] which is cleared by
  /// [_clearCaches] at the start of each [calculatePosition] call.
  Set<String> _collectBloodDescendantIds(Node<E> node) {
    final String rootId = idProvider(node.data);
    if (_bloodDescCache.containsKey(rootId)) return _bloodDescCache[rootId]!;

    final Set<String> ids = {};
    final Queue<String> queue = Queue()..add(rootId);

    while (queue.isNotEmpty) {
      final id = queue.removeFirst();
      if (!ids.add(id)) continue;

      final n = nodes.where((n) => idProvider(n.data) == id).firstOrNull;
      if (n == null) continue;
      for (final child in getChildren([n])) {
        final cid = idProvider(child.data);
        if (!ids.contains(cid)) queue.add(cid);
      }
    }

    _bloodDescCache[rootId] = ids;
    return ids;
  }

  // ---------------------------------------------------------------------------
  // Root ordering: place connected families adjacent to minimise crossings
  // ---------------------------------------------------------------------------

  /// Orders root nodes so that families linked by marriage are placed next to
  /// each other. This is the primary technique for reducing the long horizontal
  /// marriage lines that cross parent-child connectors from intermediate families.
  ///
  /// Algorithm (greedy nearest-neighbour):
  /// 1. Pre-compute the "family member" set for every root — all people reachable
  ///    via parent-child or spouse edges from that root.
  /// 2. Start with the first root (males before females, then alphabetical).
  /// 3. At each step pick the unplaced root with the most marriage connections
  ///    to any already-placed root.
  /// 4. Unconnected roots are appended in the original order.
  List<Node<E>> _orderRootsByConnectivity(List<Node<E>> roots) {
    if (roots.length <= 2) return roots; // Trivial — nothing to reorder

    // Pre-compute family member sets (BFS over children + spouses)
    final Map<String, Set<String>> familyOf = {
      for (final r in roots) idProvider(r.data): _getFamilyMembers(r),
    };

    // Count bi-directional marriage links between two family sets
    int marriagesBetween(Set<String> fA, Set<String> fB) {
      int count = 0;
      for (final id in fA) {
        try {
          final n = nodes.firstWhere((n) => idProvider(n.data) == id);
          count += (spousesProvider(n.data) ?? []).where(fB.contains).length;
        } catch (_) {}
      }
      return count;
    }

    final List<Node<E>> ordered = [roots.first];
    final Set<String> placed = {idProvider(roots.first.data)};
    final List<Node<E>> remaining = roots.skip(1).toList();

    while (remaining.isNotEmpty) {
      int bestScore = -1;
      int bestIdx = 0;

      for (int i = 0; i < remaining.length; i++) {
        final candidateId = idProvider(remaining[i].data);
        int score = 0;
        for (final placedId in placed) {
          score += marriagesBetween(familyOf[placedId]!, familyOf[candidateId]!);
        }
        if (score > bestScore) {
          bestScore = score;
          bestIdx = i;
        }
      }

      final next = remaining.removeAt(bestIdx);
      ordered.add(next);
      placed.add(idProvider(next.data));
    }

    return ordered;
  }

  /// Returns all people reachable from [root] through parent-child or spouse
  /// edges (i.e. the entire connected family sub-graph). Used to detect whether
  /// two root families share marriage connections.
  Set<String> _getFamilyMembers(Node<E> root) {
    final Set<String> visited = {};
    final Queue<String> queue = Queue()..add(idProvider(root.data));

    while (queue.isNotEmpty) {
      final id = queue.removeFirst();
      if (!visited.add(id)) continue; // already seen

      try {
        final node = nodes.firstWhere((n) => idProvider(n.data) == id);
        // Traverse children
        for (final child in getChildren([node])) {
          final cid = idProvider(child.data);
          if (!visited.contains(cid)) queue.add(cid);
        }
        // Traverse spouses
        for (final spouse in getSpouseList(node.data)) {
          final sid = idProvider(spouse.data);
          if (!visited.contains(sid)) queue.add(sid);
        }
      } catch (_) {}
    }

    return visited;
  }
}
