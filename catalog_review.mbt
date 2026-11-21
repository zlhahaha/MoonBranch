///|
#derive(ToJson)
pub(all) struct ReviewComponent {
  tables : Array[String]
  cyclic : Bool
  direct_dependencies : Array[String]
}

///|
#derive(ToJson)
pub(all) struct ScopeReview {
  components : Array[ReviewComponent]
  reachable_from_roots : Array[String]
  not_reached_from_roots : Array[String]
  findings : Array[Finding]
}

///|
pub extend ReviewComponent with @json.ToJson::{to_json}

///|
pub extend ScopeReview with @json.ToJson::{to_json}

///|
priv struct ReviewGraph {
  names : Array[String]
  forward : Array[Array[Int32]]
  reverse : Array[Array[Int32]]
  index : Map[String, Int32]
}

///|
fn review_graph(spec : Spec) -> ReviewGraph {
  let names = spec.tables.map(fn(t) { t.name })
  names.sort()
  let index : Map[String, Int32] = Map([])
  let forward : Array[Array[Int32]] = []
  let reverse : Array[Array[Int32]] = []
  for i, name in names {
    index[name] = i
    forward.push([])
    reverse.push([])
  }
  for table in spec.tables {
    let child = index[table.name]
    for fk in table.foreign_keys {
      let parent = index[fk.parent]
      if !forward[child].contains(parent) {
        forward[child].push(parent)
        reverse[parent].push(child)
      }
    }
  }
  for edges in forward {
    edges.sort()
  }
  for edges in reverse {
    edges.sort()
  }
  { names, forward, reverse, index, }
}

///|
fn review_order(graph : ReviewGraph) -> Array[Int32] {
  let visited = Array::make(graph.names.length(), false)
  let output : Array[Int32] = []
  for start = 0; start < visited.length(); start = start + 1 {
    if visited[start] {
      continue
    }
    visited[start] = true
    let stack : Array[(Int32, Int32)] = [(start, 0)]
    while !stack.is_empty() {
      let position = stack.length() - 1
      let (node, offset) = stack[position]
      let edges = graph.forward[node]
      if offset == edges.length() {
        output.push(node)
        ignore(stack.pop())
      } else {
        let next = edges[offset]
        stack[position] = (node, offset + 1)
        if !visited[next] {
          visited[next] = true
          stack.push((next, 0))
        }
      }
    }
  }
  output
}

///|
fn review_components(graph : ReviewGraph) -> Array[ReviewComponent] {
  let order = review_order(graph)
  let visited = Array::make(graph.names.length(), false)
  let components : Array[ReviewComponent] = []
  for i = order.length() - 1; i >= 0; i = i - 1 {
    let start = order[i]
    if visited[start] {
      continue
    }
    visited[start] = true
    let nodes : Array[Int32] = [start]
    for j = 0; j < nodes.length(); j = j + 1 {
      for next in graph.reverse[nodes[j]] {
        if !visited[next] {
          visited[next] = true
          nodes.push(next)
        }
      }
    }
    nodes.sort()
    let membership : Map[Int32, Bool] = Map([])
    for node in nodes {
      membership[node] = true
    }
    let dependencies : Map[String, Bool] = Map([])
    for node in nodes {
      for parent in graph.forward[node] {
        if !membership.contains(parent) {
          dependencies[graph.names[parent]] = true
        }
      }
    }
    let direct_dependencies = dependencies.keys().collect()
    direct_dependencies.sort()
    components.push({
      tables: nodes.map(fn(node) { graph.names[node] }),
      cyclic: nodes.length() > 1 || graph.forward[start].contains(start),
      direct_dependencies,
    })
  }
  components.sort_by(fn(a, b) { a.tables[0].compare(b.tables[0]) })
  components
}

///|
fn reachable_tables(spec : Spec, graph : ReviewGraph) -> Array[Bool] {
  let included = Array::make(graph.names.length(), false)
  let downstream = Array::make(graph.names.length(), false)
  let child_edges : Array[Array[Int32]] = []
  for _ in graph.names {
    child_edges.push([])
  }
  for edge in spec.follow {
    child_edges[graph.index[edge.from]].push(graph.index[edge.child])
  }
  let queue = spec.roots.map(fn(root) { (graph.index[root.table], true) })
  for i = 0; i < queue.length(); i = i + 1 {
    let (at, expands) = queue[i]
    if !included[at] {
      included[at] = true
      for parent in graph.forward[at] {
        queue.push((parent, false))
      }
    }
    if expands && !downstream[at] {
      downstream[at] = true
      for child in child_edges[at] {
        queue.push((child, true))
      }
    }
  }
  included
}

///|
/// Analyze declared dependency regions and tables that cannot be reached
/// using this recipe, without inspecting database rows.
pub fn review_scope(spec : Spec) -> ScopeReview raise BranchError {
  validate(spec)
  let graph = review_graph(spec)
  let components = review_components(graph)
  let could_be_read = reachable_tables(spec, graph)
  let reached : Array[String] = []
  let isolated : Array[String] = []
  let findings : Array[Finding] = []
  for i, name in graph.names {
    if could_be_read[i] {
      reached.push(name)
    } else {
      isolated.push(name)
      issue(
        findings, "warning", "table-unreachable", name, "no declared root or dependency path reaches this table",
      )
    }
  }
  for component in components {
    if component.cyclic {
      issue(
        findings,
        "info",
        "cyclic-component",
        component.tables[0],
        "cycle contains \{component.tables.join(", ")}; use a rehearsal to validate actual rows",
      )
    }
  }
  {
    components,
    findings,
    reachable_from_roots: reached,
    not_reached_from_roots: isolated,
  }
}
