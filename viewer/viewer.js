"use strict";

const reportField = document.querySelector("#report");
const geoField = document.querySelector("#geojson");
const status = document.querySelector("#status");
const map = document.querySelector("#map");
const indexField = document.querySelector("#observation");
const gapButton = document.querySelector("#next-gap");
const details = document.querySelector("#details");
const svgNS = "http://www.w3.org/2000/svg";
const reasons = {
  no_candidate: "附近没有候选道路", no_connection: "在设定约束内未找到连接",
  time_gap: "长时间断采", time_order: "时间倒序或同一时刻位置冲突",
  segment_boundary: "原始轨迹分段", after_unmatched: "从未匹配点后重新开始",
  search_limit: "用尽搜索预算且未找到连接",
  missing_time: "缺少观测时间，使用静态转向规则",
  ambiguous_time: "观测时间冲突，使用静态转向规则",
  missing_utc_offset: "缺少 UTC 偏移量，使用静态转向规则",
  schedule_boundary: "无法确定经过时的时段规则，使用静态转向规则",
  unverified_road: "路网标记道路通行待核实",
};
let currentReport;
let coordinatesToView;
let selected = 0;
let loadSequence = 0;

function svg(tag, attributes) {
  const element = document.createElementNS(svgNS, tag);
  for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
  return element;
}

function declaration() {
  const defs = svg("defs", {});
  const marker = svg("marker", {id: "direction", viewBox: "0 0 8 8", refX: 6, refY: 4,
    markerWidth: 4, markerHeight: 4, orient: "auto-start-reverse"});
  marker.append(svg("path", {d: "M 0 0 L 8 4 L 0 8 z", fill: "context-stroke"}));
  defs.append(marker);
  return defs;
}

function source(point) {
  return [point.observation.point.lon, point.observation.point.lat];
}

function legGeometry(feature) {
  const geometry = feature.geometry;
  return geometry?.type === "LineString" && Array.isArray(geometry.coordinates)
    ? geometry.coordinates : [];
}

function makeProjection(points) {
  let left = Infinity;
  let right = -Infinity;
  let bottom = Infinity;
  let top = -Infinity;
  for (const [lon, lat] of points) {
    left = Math.min(lon, left);
    right = Math.max(lon, right);
    bottom = Math.min(lat, bottom);
    top = Math.max(lat, top);
  }
  const lonScale = Math.max(0.02, Math.cos((bottom + top) / 2 * Math.PI / 180));
  const zoom = Math.min(910 / Math.max((right - left) * lonScale, 0.00001),
    510 / Math.max(top - bottom, 0.00001));
  return ([lon, lat]) => [500 + (lon - (left + right) / 2) * lonScale * zoom,
    300 - (lat - (bottom + top) / 2) * zoom];
}

function select(index) {
  if (!currentReport) return;
  const point = currentReport.points[index];
  if (!point) return;
  selected = index;
  indexField.value = index + 1;
  const values = [
    ["源记录", currentReport.source_records?.[index] ?? index + 1],
    ["原始坐标", source(point).join(", ")],
    ["匹配状态", point.status === "unmatched" ? "未匹配" :
      point.status === "constraint_unverified" ? "通行约束待核实" : "已匹配"],
    ["道路与方向", point.road_id ?? "—"],
    ["偏移", point.distance_m == null ? "—" : point.distance_m.toFixed(1) + " m"],
    ["原因", reasons[point.reason] ?? point.reason ?? "—"],
  ];
  if (point.observation.time_ms != null) {
    values.push(["观测时间", new Date(Number(point.observation.time_ms)).toISOString()]);
  }
  const leg = currentReport.legs.find(item => item.last_point === index);
  if (leg) {
    values.push(["连接依据", leg.uses_time ? "位置与时间" : "几何匹配"]);
    values.push(["连接道路", leg.roads.map(part => part.road_id).join(" → ")]);
    for (const note of leg.constraint_notes ?? []) {
      const source = note.relation_id == null ? note.road_id : note.road_id + " / OSM 关系 " + note.relation_id;
      values.push(["通行约束待核实", (reasons[note.code] ?? note.detail ?? note.code) + " · " + source]);
    }
    if (leg.search_limited) {
      values.push(["搜索预算", "已找到可行连接，部分候选路径未完成搜索"]);
    }
  }
  details.replaceChildren();
  for (const [key, value] of values) {
    const term = document.createElement("dt");
    const definition = document.createElement("dd");
    term.textContent = key;
    definition.textContent = value;
    details.append(term, definition);
  }
  map.querySelector(".selected")?.remove();
  const [x, y] = coordinatesToView(source(point));
  if (x >= 0 && x <= 1000 && y >= 0 && y <= 600) {
    map.append(svg("circle", {cx: x, cy: y, r: 5, class: "selected"}));
  }
}

function render(report, geojson) {
  if (report.version !== 1 || !Array.isArray(report.points) ||
      !Array.isArray(report.legs) || geojson.type !== "FeatureCollection" ||
      !Array.isArray(geojson.features)) throw new Error("请输入有效的 MoonMapMatch 输出。");
  const areas = geojson.features.map(legGeometry);
  const footprint = areas.flat();
  if (footprint.length === 0) footprint.push(...report.points.map(source));
  if (footprint.length > 0) coordinatesToView = makeProjection(footprint);
  map.replaceChildren(declaration());
  const overlay = document.createDocumentFragment();
  areas.forEach((coordinates, index) => {
    if (coordinates.length < 2) return;
    const view = coordinates.map(coordinatesToView);
    const feature = geojson.features[index];
    const arrow = Math.hypot(view.at(-1)[0] - view[0][0], view.at(-1)[1] - view[0][1]) >= 18;
    overlay.append(svg("polyline", {points: view.map(pair => pair.join(",")).join(" "),
      class: "route" + (feature.properties?.constraint_unverified ? " uncertain" : ""),
      ...(arrow ? {"marker-end": "url(#direction)"} : {})}));
  });
  report.points.forEach((point, index) => {
    const [x, y] = coordinatesToView(source(point));
    if (x < 0 || x > 1000 || y < 0 || y > 600) return;
    const item = svg("circle", {cx: x, cy: y, r: point.reason ? 3.3 : 2,
      class: "observation" + (point.reason ? " gap" : ""), "data-observation": index});
    overlay.append(item);
  });
  map.append(overlay);
  currentReport = report;
  indexField.disabled = report.points.length === 0;
  indexField.max = report.points.length;
  gapButton.disabled = !report.points.some(point => point.reason);
  const gaps = report.points.filter(point => point.reason).length;
  const issues = report.input_issues ?? [];
  const issuePanel = document.querySelector("#input-issues");
  issuePanel.hidden = issues.length === 0;
  issuePanel.open = issues.length > 0;
  document.querySelector("#issue-count").textContent = issues.length;
  const issueItems = document.createDocumentFragment();
  for (const issue of issues) {
    const item = document.createElement("li");
    item.textContent = `记录 ${issue.record} · ${issue.reason}`;
    issueItems.append(item);
  }
  document.querySelector("#issue-list").replaceChildren(issueItems);
  status.textContent = `${report.points.length} 个观察点 · ${report.legs.length} 段匹配连接 · ${gaps} 处匹配诊断 · ${issues.length} 处输入诊断`;
  details.replaceChildren();
  if (report.points.length > 0) select(0);
}

async function loadFiles() {
  const sequence = ++loadSequence;
  if (!reportField.files[0] || !geoField.files[0]) return;
  try {
    const [report, geojson] = await Promise.all([reportField.files[0].text(), geoField.files[0].text()]);
    if (sequence === loadSequence) render(JSON.parse(report), JSON.parse(geojson));
  } catch (error) {
    if (sequence !== loadSequence) return;
    currentReport = undefined;
    map.replaceChildren();
    details.replaceChildren();
    document.querySelector("#input-issues").hidden = true;
    indexField.disabled = true;
    gapButton.disabled = true;
    status.textContent = error.message;
  }
}

reportField.addEventListener("change", loadFiles);
geoField.addEventListener("change", loadFiles);
indexField.addEventListener("change", () => select(Number(indexField.value) - 1));
map.addEventListener("click", event => {
  const value = event.target.getAttribute("data-observation");
  if (value !== null) select(Number(value));
});
gapButton.addEventListener("click", () => {
  if (!currentReport) return;
  const points = currentReport.points;
  for (let step = 1; step <= points.length; step++) {
    const next = (selected + step) % points.length;
    if (points[next].reason) { select(next); return; }
  }
});
