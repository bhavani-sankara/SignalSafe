import { isPoint, round5, straightKm, thin, type Route } from "../_shared/shape.ts";

export type Mode = "car" | "bicycle" | "motorcycle" | "scooter" | "transit";

export function routingUrl(base: string, key: string, stops: number[][], mode: Mode, avoid: string[]) {
  const url = new URL(base + "/v1/routing");
  url.searchParams.set("waypoints", stops.map(([x,y]) => y + "," + x).join("|"));
  url.searchParams.set("mode", mode === "car" ? "drive" : mode);
  if (mode === "transit") url.searchParams.set("details", "instruction_details");
  url.searchParams.set("format", "geojson");
  url.searchParams.set("lang", "en");
  if (avoid.length) {
    if (mode === "transit" || (mode !== "car" && avoid.some(x => x !== "ferries"))) {
      throw Error("Unsupported avoidance");
    }
    url.searchParams.set("avoid", avoid.map(x => x === "tollways" ? "tolls" : x).join("|"));
    url.searchParams.set("details", "route_details");
  }
  url.searchParams.set("apiKey", key);
  return url;
}

type Step = {distance: number; instruction?: {text?: string; type?: string}; toll?: boolean; ferry?: boolean; road_class?: string};
type Feature = {
  geometry: {type: string; coordinates: number[][][]};
  properties: {distance: number; time: number; legs: {steps: Step[]}[]; toll?: boolean; ferry?: boolean};
};

// A transit request can return a walk-only route. Only display an itinerary
// with an actual ride, never a walk to a station or a bus driver's route.
export function transitPreview(data: {features: Feature[]}) {
  const p = data.features[0]?.properties;
  if (!p) return null;
  if (!Number.isFinite(p.time) || p.time <= 0) throw Error("Invalid transit time");
  const steps = [];
  for (const leg of p.legs) {
    for (const {instruction} of leg.steps) {
      const text = instruction?.text?.trim();
      if (!text) continue;
      const ride = ["Transit", "TransitTransfer", "TransitRemainOn"].includes(instruction?.type ?? "");
      steps.push({text, ride});
    }
  }
  return steps.some(s => s.ride)
    ? {durationMin: Math.max(1, Math.round(p.time / 60)), steps}
    : null;
}

export function fromGeoapify(data: {features: Feature[]}, stops: number[][], avoid: string[]) {
  const {geometry,properties:p} = data.features[0];
  const lines = geometry.coordinates;
  if (geometry.type !== "MultiLineString" || lines.length !== stops.length-1 ||
      p.legs.length !== lines.length || !Number.isFinite(p.distance) || !Number.isFinite(p.time)
      || p.distance <= 0 || p.time <= 0) throw Error("Invalid route");
  const point = ([lng,lat]:number[]) => ({lat,lng});
  const steps: Route["steps"] = [];
  const points: Route["points"] = [];
  const snapped = [];
  for (const [i,line] of lines.entries()) {
    if (line.length < 2 || !line.every(c=>isPoint(point(c))) ||
      straightKm(point(line[0]),point(stops[i])) > 2 ||
      straightKm(point(line[line.length-1]),point(stops[i+1])) > 2) throw Error("Invalid waypoint");
    if (i) {
      const prev=lines[i-1];
      if (straightKm(point(prev[prev.length-1]),point(line[0])) > .05) throw Error("Disconnected legs");
      snapped.push(point(line[0]));
    }
    for (const [lng,lat] of thin(line,Math.floor(3000/lines.length))) {
      points.push([round5(lat),round5(lng)]);
    }
    for (const s of p.legs[i].steps) {
      if ((avoid.includes("tollways") && (p.toll || s.toll)) ||
          (avoid.includes("highways") && (!s.road_class || s.road_class==="motorway")) ||
          (avoid.includes("ferries") && (p.ferry || s.ferry))) throw Error("Avoidance not met");
      if (!Number.isFinite(s.distance) || s.distance < 0) throw Error("Invalid step");
      const text = s.instruction?.text;
      if (text) steps.push({text,distanceKm:s.distance/1000});
      else if (steps.length) steps[steps.length-1].distanceKm+=s.distance/1000;
    }
  }
  if (!steps.length) throw Error("Missing directions");
  return {routes:[{distanceKm:p.distance/1000,durationMin:Math.max(1,Math.round(p.time/60)),points,steps}],
    routeOptionsVersion:1,snapped,provider:"Geoapify", attribution:"Powered by Geoapify · © OpenStreetMap contributors"};
}
