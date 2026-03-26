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

  /// Clears all caches when items change
  // @override
  // set items(List<E> items) {
  //   _clearCaches();
  //   super.items = items;
  // }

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

  /// Calculates the positions of all nodes in the genogram
  ///
  /// This is the core layout algorithm for the genogram. It:
  /// 1. Identifies root nodes (individuals with no parents)
  /// 2. For each root, recursively lays out their family tree
  /// 3. Positions male-female couples side by side
  /// 4. Positions children below their parents
  /// 5. Ensures proper spacing between family units
  /// 6. Centers parent groups above their children
  ///
  /// [center]: Whether to center the graph after layout (default: true)
  @override
  void calculatePosition({bool center = true}) {
    // Clear caches before recalculating positions
    _clearCaches();

    // Track nodes that have been positioned to avoid duplicates
    final Set<Node<E>> laidOut = <Node<E>>{};

    // For each level (generation), track the rightmost edge (or bottommost edge for leftToRight)
    // to prevent overlaps
    final Map<int, double> levelEdges = {};

    // Minimum position to ensure nothing goes negative
    final double minPos = spacing * 2;

    /// Internal helper: Gets all children of a given couple group
    ///
    /// A couple group is a list of nodes that form a family unit (husband, wife/wives)
    /// This function finds all children whose father or mother is in the couple group.
    ///
    /// [parents]: List of parent nodes forming a couple group
    /// Returns all nodes that have a parent in the input list
    List<Node<E>> getChildrenForGroup(List<Node<E>> parents) {
      // Extract IDs from all parents in the couple group
      final parentIds = parents.map((p) => idProvider(p.data)).toSet();

      // Return all nodes whose father, mother, or additional parent ID is in the parent set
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

    /// Recursive function to layout a family subtree
    ///
    /// This function positions a node, its spouses, and all descendants.
    /// Returns the total width (or height for leftToRight) required for this subtree.
    ///
    /// [node]: Current node being positioned
    /// [x]: Starting x-coordinate for this node
    /// [y]: Y-coordinate for this node
    /// [level]: Current generation level (0 = roots)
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
        return 0; // No additional space required
      }

      // Build the couple group (a husband and his wife/wives, or just a single individual)
      final List<Node<E>> coupleGroup = <Node<E>>[];

      // Handle male nodes - include the man and all his spouses in the group
      if (isMale(node.data)) {
        // Add the male node first
        coupleGroup.add(node);
        laidOut.add(node);

        // Get all spouses, regardless of whether they've been positioned
        final List<Node<E>> spouses = getSpouseList(node.data);

        // For any spouse that has been positioned already, remove from laidOut
        // so they can be repositioned with this husband
        for (final spouse in spouses) {
          laidOut.remove(spouse);
        }

        // With 2+ spouses: put the first spouse on the LEFT of the husband for
        // a symmetric layout — Wife1 — Husband — Wife2 — Wife3 ...
        // With a single spouse: keep the standard [Husband, Wife] order.
        if (spouses.length >= 2) {
          coupleGroup.insert(0, spouses.first); // first wife to the LEFT
          laidOut.add(spouses.first);
          coupleGroup.addAll(spouses.sublist(1)); // remaining wives to the RIGHT
          laidOut.addAll(spouses.sublist(1));
        } else {
          coupleGroup.addAll(spouses);
          laidOut.addAll(spouses);
        }
      }
      // Handle female nodes - if processing a female directly, she forms her own group
      else {
        // Check if this woman is a spouse of a male we'll process later
        // If so, skip her as she'll be positioned with her husband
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

      // If no nodes in couple group (might happen if we skip a female spouse), return 0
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

      // Check if we need to adjust position to avoid overlapping with existing nodes
      if (levelEdges.containsKey(level)) {
        if (orientation == GraphOrientation.topToBottom) {
          // Ensure we start after the rightmost node at this level plus spacing
          x = max(x, levelEdges[level]! + spacing);
        } else {
          // For leftToRight, ensure we start after the bottommost node plus spacing
          y = max(y, levelEdges[level]! + spacing);
        }
      } else {
        levelEdges[level] = orientation == GraphOrientation.topToBottom ? x : y;
      }

      // Calculate the total width or height needed for this couple group
      final int groupCount = coupleGroup.length;
      final double groupSpacing = groupCount > 1 ? spouseSpacing : spacing;
      final double groupSize = groupCount *
              (orientation == GraphOrientation.topToBottom
                  ? boxSize.width
                  : boxSize.height) +
          (groupCount - 1) * groupSpacing;

      // Position each person in the couple group in a row or column depending on orientation
      for (int i = 0; i < groupCount; i++) {
        final double offset = i *
            (orientation == GraphOrientation.topToBottom
                ? boxSize.width + groupSpacing
                : boxSize.height + groupSpacing);

        if (orientation == GraphOrientation.topToBottom) {
          final double nodeX = x + offset;
          coupleGroup[i].position = Offset(nodeX, y);
        } else {
          final double nodeY = y + offset;
          coupleGroup[i].position = Offset(x, nodeY);
        }
      }

      // Get all children for this couple group that haven't been positioned yet
      List<Node<E>> children = getChildrenForGroup(coupleGroup)
          .where((child) => !laidOut.contains(child))
          .toList();

      // Sort children using the dedicated method
      sortChildrenBySiblingGroups(children, coupleGroup);

      // If no children, this subtree is just the couple group with no descendants
      if (children.isEmpty) {
        // Update the edge for this level
        levelEdges[level] = orientation == GraphOrientation.topToBottom
            ? x + groupSize
            : y + groupSize;
        return groupSize;
      }

      // Distance for children from parent
      final double childDistance = generationStep;

      // Position coordinates for children based on orientation
      final double childrenX =
          orientation == GraphOrientation.topToBottom ? x : x + childDistance;

      final double childrenY =
          orientation == GraphOrientation.topToBottom ? y + childDistance : y;

      double childrenTotalSize =
          0; // Track total width/height required for all children
      double childPos =
          orientation == GraphOrientation.topToBottom ? childrenX : childrenY;

      // Position each child and their descendants recursively
      for (final child in children) {
        // For each child, calculate the size of their entire subtree
        final double subtreeSize = orientation == GraphOrientation.topToBottom
            ? layoutFamily(child, childPos, childrenY, level + 1)
            : layoutFamily(child, childrenX, childPos, level + 1);

        // Add this subtree's size to the running total
        childrenTotalSize += subtreeSize;

        // Move the next child's position, adding extra spacing
        childPos += subtreeSize + spacing * 1.5;
      }

      // Calculate true children size by removing the extra spacing after the last child
      final double trueChildrenSize = children.isNotEmpty
          ? childrenTotalSize -
              spacing * 0.5 // Remove extra spacing from last child
          : 0;

      // Center the parent couple group above/before their children to make the tree visually balanced
      double parentCenter, childrenCenter, shift;

      if (orientation == GraphOrientation.topToBottom) {
        parentCenter = x + groupSize / 2;
        childrenCenter = x + trueChildrenSize / 2;
      } else {
        parentCenter = y + groupSize / 2;
        childrenCenter = y + trueChildrenSize / 2;
      }

      shift = childrenCenter - parentCenter;

      // Only apply shifts when there are actually children and their size is greater than parents
      if (children.isNotEmpty && trueChildrenSize > groupSize) {
        // Apply the shift to each parent in the couple group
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

      // The total size of this subtree is the maximum of:
      // - couple group size (parents)
      // - total size of all children subtrees
      final totalSize = max(groupSize, trueChildrenSize);

      // Update the edge for this level
      levelEdges[level] = orientation == GraphOrientation.topToBottom
          ? x + totalSize
          : y + totalSize;

      // Return the total size needed for this entire family subtree
      return totalSize;
    }

    // Sort roots male-first / alphabetical as the base order, then reorder so
    // that families connected by marriage are placed adjacent to each other.
    // This is the primary mechanism for reducing long crossing marriage lines.
    List<Node<E>> sortedRoots = [...roots];
    sortedRoots.sort((a, b) {
      if (isMale(a.data) && !isMale(b.data)) return -1;
      if (!isMale(a.data) && isMale(b.data)) return 1;
      return idProvider(a.data).compareTo(idProvider(b.data));
    });
    sortedRoots = _orderRootsByConnectivity(sortedRoots);

    // Process each root node (individuals with no parents)
    double currentPos = minPos; // Start with minimum position value

    for (final root in sortedRoots) {
      if (laidOut.contains(root)) continue; // Skip if already positioned

      // Layout this root's entire family tree and get its size
      final double subtreeSize = orientation == GraphOrientation.topToBottom
          ? layoutFamily(root, currentPos, 0, 0)
          : layoutFamily(root, 0, currentPos, 0);

      // Move to the position for the next root, adding extra spacing
      currentPos += subtreeSize + spacing * 3;
    }

    setState?.call(() {});
    // Center the graph if requested
    if (center) {
      centerGraph?.call();
    }
  }

  /// Sorts children by sibling groups to keep children of the same parents together,
  /// with a secondary sort by the x-position of already-positioned spouses to
  /// reduce marriage-line crossings.
  ///
  /// This method organizes children in a logical order:
  /// 1. Children of the husband (male in couple) come first
  /// 2. Children with the same mother are grouped together
  /// 3. Children are ordered based on their mother's actual x-position in the couple group
  /// 4. Within the same sibling group, children whose spouses are already positioned
  ///    to the left are placed leftmost — this shortens marriage lines and reduces
  ///    the chance of crossing parent-child lines from other families
  /// 5. Children without a specified mother come before those with mothers
  ///
  /// [children]: List of child nodes to sort
  /// [coupleGroup]: List of parent nodes forming a family unit
  void sortChildrenBySiblingGroups(
      List<Node<E>> children, List<Node<E>> coupleGroup) {
    children.sort((a, b) {
      // First, identify the husband in the couple group (if any)
      final Node<E>? husband =
          coupleGroup.where((node) => isMale(node.data)).firstOrNull;

      if (husband != null) {
        final String husbandId = idProvider(husband.data);

        // Get all wives ordered by their actual x-position (left to right).
        // Using actual positions rather than list indices is more robust when
        // the couple group has been shifted or reordered during layout.
        final List<Node<E>> wives = coupleGroup
            .where((node) => !isMale(node.data))
            .toList()
          ..sort((w1, w2) => w1.position.dx.compareTo(w2.position.dx));
        final List<String> spouseIds =
            wives.map((node) => idProvider(node.data)).toList();

        // Check if each child belongs to the husband
        final bool aIsHusbandChild = fatherProvider(a.data) == husbandId;
        final bool bIsHusbandChild = fatherProvider(b.data) == husbandId;

        if (aIsHusbandChild && bIsHusbandChild) {
          // Both are husband's children — group by mother
          final String? aMotherId = motherProvider(a.data);
          final String? bMotherId = motherProvider(b.data);

          // Children without a recorded mother come first (fewer connections = less crossing)
          if (aMotherId == null && bMotherId != null) return -1;
          if (aMotherId != null && bMotherId == null) return 1;
          if (aMotherId == null && bMotherId == null) {
            // Same group (no mother) — use spouse position as tiebreaker
            return _compareBySpouseX(a, b);
          }

          // Both have mothers — sort by the mother's left-to-right position
          final int aMotherIndex = spouseIds.indexOf(aMotherId!);
          final int bMotherIndex = spouseIds.indexOf(bMotherId!);

          if (aMotherIndex != -1 && bMotherIndex != -1) {
            if (aMotherIndex != bMotherIndex) return aMotherIndex - bMotherIndex;
            // Same mother → use spouse position as tiebreaker
            return _compareBySpouseX(a, b);
          }

          if (aMotherIndex != -1) return -1;
          if (bMotherIndex != -1) return 1;

          // Both mothers outside couple group — use spouse position as tiebreaker
          return _compareBySpouseX(a, b);
        }

        // Only one is the husband's child — husband's child comes first
        if (aIsHusbandChild && !bIsHusbandChild) return -1;
        if (!aIsHusbandChild && bIsHusbandChild) return 1;
      }

      // Default fallback: sort by parent combinations, then spouse position
      final aFather = fatherProvider(a.data);
      final bFather = fatherProvider(b.data);
      final aMother = motherProvider(a.data);
      final bMother = motherProvider(b.data);

      final aCombo = '${aFather ?? ""}:${aMother ?? ""}';
      final bCombo = '${bFather ?? ""}:${bMother ?? ""}';
      final comboResult = aCombo.compareTo(bCombo);
      if (comboResult != 0) return comboResult;

      return _compareBySpouseX(a, b);
    });
  }

  /// Compares two nodes by the average x-position of their already-positioned spouses.
  ///
  /// Returns negative if [a]'s spouses are further left than [b]'s, positive if
  /// further right, and 0 if neither has positioned spouses yet.
  /// Placing children with left-side spouses to the left of their sibling group
  /// shortens marriage lines and reduces crossings with parent-child lines.
  int _compareBySpouseX(Node<E> a, Node<E> b) {
    final double? aX = _averagePositionedSpouseX(a);
    final double? bX = _averagePositionedSpouseX(b);
    if (aX != null && bX != null) return aX.compareTo(bX);
    if (aX != null) return -1; // a has a positioned spouse; put it first (left)
    if (bX != null) return 1;  // b has a positioned spouse; put it first (left)
    return 0;
  }

  /// Returns the average x-position of already-positioned spouses of [node],
  /// or null if none of the node's spouses have been positioned yet.
  ///
  /// A node is considered "positioned" when its x-coordinate is greater than zero,
  /// since the layout always places nodes at x >= spacing * 2 > 0.
  double? _averagePositionedSpouseX(Node<E> node) {
    final List<double> xs = getSpouseList(node.data)
        .where((s) => s.position.dx > 0)
        .map((s) => s.position.dx)
        .toList();
    if (xs.isEmpty) return null;
    return xs.reduce((a, b) => a + b) / xs.length;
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
