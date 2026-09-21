"""Build a Kibana saved-objects NDJSON for the TI lab dashboards.

Usage:  python build_dashboard.py [<ti-indicators data view id>] [out.ndjson]

Two dashboards:
- "TI Lab · Live Pipeline" on `ti-observables`, the index NiFi fills from the
  collectors. Its data view is part of the output (fixed id `ti-observables`,
  time field `first_seen`), so it needs nothing beforehand.
- "TI Lab · Threat Indicators" on `ti-indicators`, the reference set written
  by the seeder (scripts/seed_data.ps1). Built only when that data view's id
  is given, since the seeder creates it.

Produces aggregation-based visualizations; import with the Kibana _import API.
"""
import json
import os
import sys

REFERENCE_VIEW_ID = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] != "-" else None
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(__file__), "ti-lab-dashboard.ndjson")
LIVE_VIEW_ID = "ti-observables"


def viz(vid, title, vis_state, view_id, query="", filters=None):
    ss = {"query": {"query": query, "language": "kuery"}, "filter": filters or [],
          "indexRefName": "kibanaSavedObjectMeta.searchSourceJSON.index"}
    return {
        "id": vid,
        "type": "visualization",
        "attributes": {
            "title": title,
            "visState": json.dumps(vis_state),
            "uiStateJSON": "{}",
            "description": "",
            "version": 1,
            "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps(ss)},
        },
        "references": [{
            "name": "kibanaSavedObjectMeta.searchSourceJSON.index",
            "type": "index-pattern",
            "id": view_id,
        }],
    }


def metric_state(title):
    return {"title": title, "type": "metric",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}}],
            "params": {"addTooltip": True, "addLegend": False, "type": "metric",
                       "metric": {"percentageMode": False, "useRanges": False, "colorSchema": "Green to Red",
                                  "metricColorMode": "None", "colorsRange": [{"from": 0, "to": 100000}],
                                  "labels": {"show": True}, "invertColors": False,
                                  "style": {"bgFill": "#000", "bgColor": False, "labelColor": False,
                                            "subText": "", "fontSize": 48}}}}


def pie_state(field, size=10):
    return {"title": field, "type": "pie",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "segment",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1",
                                 "otherBucket": False, "missingBucket": False}}],
            "params": {"type": "pie", "addTooltip": True, "addLegend": True, "legendPosition": "right",
                       "isDonut": True, "labels": {"show": True, "values": True, "last_level": True, "truncate": 100}}}


def _axes(horizontal):
    cat_pos = "left" if horizontal else "bottom"
    val_pos = "bottom" if horizontal else "left"
    return ([{"id": "CategoryAxis-1", "type": "category", "position": cat_pos, "show": True, "style": {},
              "scale": {"type": "linear"}, "labels": {"show": True, "truncate": 100, "filter": not horizontal},
              "title": {}}],
            [{"id": "ValueAxis-1", "name": "LeftAxis-1", "type": "value", "position": val_pos, "show": True,
              "style": {}, "scale": {"type": "linear", "mode": "normal"},
              "labels": {"show": True, "rotate": 0, "filter": False, "truncate": 100}, "title": {"text": "Count"}}])


def _bar_params(horizontal):
    cat, val = _axes(horizontal)
    return {"type": "histogram", "grid": {"categoryLines": False}, "categoryAxes": cat, "valueAxes": val,
            "seriesParams": [{"show": True, "type": "histogram", "mode": "normal",
                              "data": {"label": "Count", "id": "1"}, "valueAxis": "ValueAxis-1",
                              "drawLinesBetweenPoints": True, "lineWidth": 2, "showCircles": True,
                              "interpolate": "linear"}],
            "addTooltip": True, "addLegend": False, "legendPosition": "right", "times": [],
            "addTimeMarker": False, "labels": {"show": False},
            "thresholdLine": {"show": False, "value": 10, "width": 1, "style": "full", "color": "#E7664C"}}


def bar_state(field, size=10, horizontal=False):
    return {"title": field, "type": "horizontal_bar" if horizontal else "histogram",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "segment",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1",
                                 "otherBucket": False, "missingBucket": False}}],
            "params": _bar_params(horizontal)}


def timeline_state(title, field):
    return {"title": title, "type": "histogram",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "date_histogram", "schema": "segment",
                      "params": {"field": field, "useNormalizedEsInterval": True, "scaleMetricValues": False,
                                 "interval": "auto", "drop_partials": False, "min_doc_count": 1,
                                 "extended_bounds": {}}}],
            "params": _bar_params(False)}


def table_state(title, field, size=10):
    return {"title": title, "type": "table",
            "aggs": [{"id": "1", "enabled": True, "type": "count", "schema": "metric", "params": {}},
                     {"id": "2", "enabled": True, "type": "terms", "schema": "bucket",
                      "params": {"field": field, "size": size, "order": "desc", "orderBy": "1"}}],
            "params": {"perPage": 10, "showPartialRows": False, "showMetricsAtAllLevels": False,
                       "showTotalRows": True, "showToolbar": True,
                       "sort": {"columnIndex": None, "direction": None}}}


def dashboard(did, title, description, panels_spec, vises):
    """panels_spec: [(visualization id, x, y, w, h)] on Kibana's 48-wide grid."""
    panels, refs = [], []
    for i, (vid, x, y, w, h) in enumerate(panels_spec, start=1):
        name = f"panel_{i}"
        panels.append({"version": "8.15.0", "type": "visualization",
                       "gridData": {"x": x, "y": y, "w": w, "h": h, "i": str(i)},
                       "panelIndex": str(i), "embeddableConfig": {"enhancements": {}}, "panelRefName": name})
        refs.append({"name": name, "type": "visualization", "id": vid})
    assert {p[0] for p in panels_spec} == {v["id"] for v in vises}, "layout and visualizations differ"
    return {
        "id": did, "type": "dashboard",
        "attributes": {
            "title": title,
            "description": description,
            "panelsJSON": json.dumps(panels),
            "optionsJSON": json.dumps({"useMargins": True, "hidePanelTitles": False, "syncColors": False}),
            "timeRestore": True, "timeTo": "now", "timeFrom": "now-30d",
            "refreshInterval": {"pause": True, "value": 0}, "version": 1,
            "kibanaSavedObjectMeta": {"searchSourceJSON": json.dumps({"query": {"query": "", "language": "kuery"},
                                                                      "filter": []})},
        },
        "references": refs,
    }


objects = []

# ---- live pipeline: ti-observables ----
# first_seen is the time field: it comes from the source, whereas ingested_at
# says when the platform received it (both survive a NiFi re-read)
objects.append({"id": LIVE_VIEW_ID, "type": "index-pattern",
                "attributes": {"title": "ti-observables", "name": "ti-observables",
                               "timeFieldName": "first_seen"},
                "references": []})
live = [
    viz("live-viz-count", "Live · Total IOCs", metric_state("Total IOCs"), LIVE_VIEW_ID),
    viz("live-viz-type", "Live · By IOC Type", pie_state("type"), LIVE_VIEW_ID),
    viz("live-viz-severity", "Live · By Severity", pie_state("severity"), LIVE_VIEW_ID),
    viz("live-viz-collector", "Live · By Collector", pie_state("collector"), LIVE_VIEW_ID),
    viz("live-viz-actor", "Live · Top Threat Actors", bar_state("threat_actor", horizontal=True), LIVE_VIEW_ID),
    viz("live-viz-malware", "Live · Top Malware", bar_state("malware", horizontal=True), LIVE_VIEW_ID),
    viz("live-viz-mitre", "Live · MITRE Techniques", bar_state("mitre_technique", size=20), LIVE_VIEW_ID),
    viz("live-viz-source", "Live · Top Sources", bar_state("source", size=15, horizontal=True), LIVE_VIEW_ID),
    viz("live-viz-timeline", "Live · IOCs Over Time (first seen)",
        timeline_state("IOCs over time", "first_seen"), LIVE_VIEW_ID),
    viz("live-viz-values", "Live · Top Indicator Values", table_state("Top values", "value", size=10),
        LIVE_VIEW_ID),
]
objects += live
objects.append(dashboard(
    "ti-live-dashboard", "TI Lab · Live Pipeline",
    "What the collectors have delivered through NiFi (ti-observables). Severity, "
    "actor, malware and MITRE only exist for records that carry them (the mock "
    "collector's); the real sources add type, source and collector only. LAB data only.",
    [("live-viz-count", 0, 0, 10, 15), ("live-viz-type", 10, 0, 13, 15),
     ("live-viz-severity", 23, 0, 12, 15), ("live-viz-collector", 35, 0, 13, 15),
     ("live-viz-actor", 0, 15, 24, 15), ("live-viz-malware", 24, 15, 24, 15),
     ("live-viz-mitre", 0, 30, 24, 15), ("live-viz-source", 24, 30, 24, 15),
     ("live-viz-timeline", 0, 45, 32, 15), ("live-viz-values", 32, 45, 16, 15)],
    live))

# ---- reference set: ti-indicators (the seeder) ----
if REFERENCE_VIEW_ID:
    reference = [
        viz("lab-viz-count", "Lab · Total IOCs", metric_state("Total IOCs"), REFERENCE_VIEW_ID),
        viz("lab-viz-type", "Lab · By IOC Type", pie_state("ioc_type"), REFERENCE_VIEW_ID),
        viz("lab-viz-severity", "Lab · By Severity", pie_state("severity"), REFERENCE_VIEW_ID),
        viz("lab-viz-actor", "Lab · Top Threat Actors", bar_state("threat_actor", horizontal=True),
            REFERENCE_VIEW_ID),
        viz("lab-viz-mitre", "Lab · MITRE Techniques", bar_state("mitre_technique", size=20),
            REFERENCE_VIEW_ID),
        viz("lab-viz-timeline", "Lab · IOCs Over Time", timeline_state("IOCs over time", "first_seen"),
            REFERENCE_VIEW_ID),
        viz("lab-viz-values", "Lab · Top Indicator Values", table_state("Top values", "value", size=10),
            REFERENCE_VIEW_ID),
    ]
    objects += reference
    objects.append(dashboard(
        "ti-lab-dashboard", "TI Lab · Threat Indicators",
        "Synthetic threat-intelligence overview (LAB data only).",
        [("lab-viz-count", 0, 0, 10, 15), ("lab-viz-type", 10, 0, 19, 15),
         ("lab-viz-severity", 29, 0, 19, 15), ("lab-viz-actor", 0, 15, 24, 15),
         ("lab-viz-mitre", 24, 15, 24, 15), ("lab-viz-timeline", 0, 30, 32, 15),
         ("lab-viz-values", 32, 30, 16, 15)],
        reference))

with open(OUT, "w", encoding="utf-8", newline="\n") as f:
    for obj in objects:
        f.write(json.dumps(obj) + "\n")

counts = {t: sum(o["type"] == t for o in objects) for t in ("index-pattern", "visualization", "dashboard")}
print(f"wrote {counts['dashboard']} dashboard(s), {counts['visualization']} visualizations, "
      f"{counts['index-pattern']} data view -> {OUT}")
if not REFERENCE_VIEW_ID:
    print("no ti-indicators data view id given: reference dashboard skipped")
