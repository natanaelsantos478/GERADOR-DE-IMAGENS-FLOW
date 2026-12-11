/** MIL state, commands, events and API extensions (declaration merging into core contracts). */
import type {
  BattleId, BattleView, CountryId, Domain, FormationId, FormationView, LonLat, ProvinceId, UnitTemplateId,
} from '../../core/contracts';
import type { OfficerView } from '../../core/contracts';

export type MilDomain = Domain | 'missile';

/** Equipment/unit group inside a formation. `k` = battalion/squadron/ship equivalents, `s` = strength 0..1. */
export interface Slot {
  t: UnitTemplateId;
  k: number;
  s: number;
}

export type BaseRef = { kind: 'city' | 'airport' | 'port'; index: number };
export type TargetRef =
  | { kind: 'city' | 'plant' | 'airport' | 'port'; index: number }
  | { kind: 'road'; index: number }
  | { kind: 'formation'; id: FormationId };

export type Order =
  | { k: 'idle' }
  | { k: 'move'; to: LonLat; attack?: boolean; retreat?: boolean; /** enemy formation being chased: the destination follows it */ chase?: FormationId; /** own formation to reinforce: merges into it on arrival */ join?: FormationId; /** air rebasing beyond range: the airfields still to hop through */ via?: LonLat[] }
  | { k: 'defend' }
  | { k: 'blockade'; port: number }
  | { k: 'strike'; target: TargetRef; phase: 'out' | 'back' };

/** Compact route. Road routes: `w` = [approachFrom, roadStart, roadEnd, finalTo] (8 numbers) and `ed` = edge*2+reverse. */
export interface Route {
  m: 'road' | 'offroad' | 'sea' | 'air';
  w: number[];
  ed: number[];
  /** Current leg index and km travelled inside it. */
  i: number;
  km: number;
  /** Total km, km already covered, eta (game hours) at planning time. */
  tot: number;
  dn: number;
  eta: number;
}

export interface Formation {
  id: FormationId;
  c: CountryId;
  n: string;
  d: Domain;
  p: LonLat;
  h: number;
  pr: ProvinceId | null;
  u: Slot[];
  /** organization, morale, experience, supply, entrenchment (0..1). */
  o: number;
  m: number;
  x: number;
  s: number;
  e: number;
  od: Order;
  rt: Route | null;
  /** True while waiting for the path planner. */
  pend?: boolean;
  home: BaseRef | null;
  bt: BattleId | null;
  /** Carrier formation (embarked) — position follows it. */
  cr?: FormationId;
  /** Game hour it came down by parachute (a battle soon after starts with the jump in the detailed battle). */
  pd?: number;
  /** Safe-conduct: going home through this country's territory after a peace (cleared on arrival or on a new order). */
  ps?: CountryId;
  /** Rebel formation hostile to this country. */
  reb?: CountryId;
  /** Fatigue 0..1 (absent = rested), equipment readiness 0..1 (absent = 1), commander id. */
  fg?: number;
  q?: number;
  cm?: string;
}

// ------------------------------------------------------------------ commanders

export type OfficerStatus = 0 | 1 | 2 | 3; // active, wounded, captured, dead / retired
export type TraitId = 'armor' | 'urban' | 'mountain' | 'winter' | 'stubborn' | 'aggressive' | 'logistic' | 'air' | 'sea';
export interface Officer {
  id: string;
  c: CountryId;
  n: string;
  d: Domain;
  /** Rank 0..4 (brigadier … marshal). */
  rk: number;
  /** Attack, defense, logistics, manoeuvre (1..10). */
  a: number;
  df: number;
  l: number;
  m: number;
  tr: TraitId[];
  /** Experience 0..1, loyalty 0..1. */
  x: number;
  ly: number;
  s: OfficerStatus;
  /** Hours until a wounded officer returns. */
  u: number;
  f: FormationId | null;
  /** Battles fought / won. */
  b: number;
  w: number;
  /** History: [hours, code, arg?] (last 8). */
  h: [number, string, string?][];
}
export interface CommandState {
  off: Record<string, Officer>;
  nx: number;
  /** War support of the population 0..100 by country. */
  ws: Record<CountryId, number>;
}

export interface Battle {
  id: BattleId;
  p: LonLat;
  pr: ProvinceId | null;
  kind: 'land' | 'naval';
  a: FormationId[];
  d: FormationId[];
  ac: CountryId[];
  dc: CountryId[];
  t0: number;
  bal: number;
  tac: boolean;
  /** Casualties in men/crew by country, plus strength lost per side (0..). */
  cas: Record<CountryId, number>;
}

/** Where finished units go: a base (city/airport/port) or an existing formation they reinforce. */
export type ProdTarget = BaseRef | { kind: 'formation'; id: FormationId };
/** Why an order is not progressing (shown to the player). */
export type ProdWait = 'money' | 'resources' | 'men' | 'line' | 'airport' | 'port';

export interface QueueItem {
  id: number;
  t: UnitTemplateId;
  qty: number;
  /** Remaining industry points of the unit in progress (0 = not started). */
  left: number;
  /** Legacy: base where units appear (older saves). */
  at: BaseRef | null;
  /** Production line chosen for the order (see `productionSites`); null = any free line. */
  site?: string | null;
  /** Line working on the unit in progress. */
  on?: string;
  /** Destination of the finished units; null = they stay where they are produced. */
  to?: ProdTarget | null;
  /** Formation gathering the units of this order (a batch becomes one formation). */
  fid?: FormationId;
  /** Why it is waiting (cleared when it progresses). */
  why?: ProdWait;
}

export interface Flight {
  id: number;
  c: CountryId;
  w: 'cruise' | 'ballistic' | 'nuke';
  from: LonLat;
  to: LonLat;
  target: TargetRef;
  t0: number;
  eta: number;
}

export interface StockState {
  cruise: number;
  ballistic: number;
  nuke: number;
}

export interface MilitaryState {
  forms: Record<FormationId, Formation>;
  battles: Record<BattleId, Battle>;
  queue: Record<CountryId, QueueItem[]>;
  stock: Record<CountryId, StockState>;
  flights: Flight[];
  /** Occupation progress: province → who and hours accumulated. */
  occ: Record<ProvinceId, { by: CountryId; h: number; t?: number }>;
  /** Fuel / ammo supply ratios by country (0..1). */
  sh: Record<CountryId, [number, number]>;
  /** Radiation zones. */
  /** Radioactive zones: centre, until when, radius in km (30 when absent: a warhead's fallout). */
  rad: { p: LonLat; until: number; r?: number }[];
  /** Marks battles left on the ground (absent in old saves). */
  scars?: Scars;
  /** Blockaded port indices → until hours (refreshed hourly). */
  blk: Record<number, number>;
  /** Per-country spending on tacticalSuspend etc. not needed; counters: */
  /** Upkeep calibration per country (real defense budget ≈ 2× scaled upkeep), fixed at world creation. */
  upk: Record<CountryId, number>;
  /** Negative road-route cache: search key → hour until which the route is considered impossible (absent in old saves). */
  np?: Record<string, number>;
  /** Commanders, war support (absent in old saves; created on load). */
  cmd?: CommandState;
  /** Ground taken in war at cell level (zone.ts): cell key → holder; absent in old saves. */
  zone?: Record<number, CountryId>;
  /** Bumped whenever `zone` changes (the map redraws the front). */
  zv?: number;
  /** Where each formation stood at the last hold update (its corridor starts there). */
  zt?: Record<FormationId, LonLat>;
  nextF: number;
  nextB: number;
  nextQ: number;
  nextFl: number;
}

export interface MilCasualtyReport {
  attackers: number;
  defenders: number;
  byCountry: Record<CountryId, number>;
}

/** Result of a tactical battle. `ref` of a squad = `${formationId}:${slotIndex}` as given by `battleForces`. */
export interface TacticalOutcome {
  battle: BattleId;
  winner: 'attackers' | 'defenders' | 'draw';
  squads: { ref: string; strength: number; morale: number; fatigue?: number }[];
  /** 0..1 damage to the city/infrastructure at the location. */
  collateral?: number;
  /** Damage (0..1 of health) the structures of the area took in the detailed battle, by site reference (sim/sites.ts). */
  sites?: { ref: string; damage: number }[];
  /** Marks the battle left on the ground, in lon/lat: craters [lon, lat, radius m, depth m], houses brought down
   * [lon, lat, radius m], burned woods [lon, lat, radius m]. */
  scars?: Scars;
}

/** Physical marks of battles on the ground (the next battle there starts with them; the globe shows burned woods). */
export interface Scars { craters: number[][]; ruins: number[][]; burned: number[][] }

declare module '../../core/contracts' {
  interface SliceMap {
    military: MilitaryState;
  }
  interface CommandMap {
    'mil.move': { formations: FormationId[]; to: LonLat; attack?: boolean };
    'mil.stop': { formations: FormationId[] };
    'mil.defend': { formations: FormationId[] };
    'mil.retreat': { formations: FormationId[] };
    'mil.blockade': { formations: FormationId[]; port: number };
    'mil.produce': { template: UnitTemplateId; qty?: number; at?: BaseRef; /** production line key */ site?: string | null; /** where the units go */ to?: ProdTarget | null };
    'mil.cancelProduction': { id: number };
    'mil.merge': { a: FormationId; b: FormationId };
    'mil.split': { formation: FormationId; slots: number[] };
    'mil.embark': { formation: FormationId; carrier: FormationId };
    'mil.disembark': { formation: FormationId };
    'mil.strike': { formation: FormationId; target: TargetRef };
    'mil.launch': { weapon: 'cruise' | 'ballistic' | 'nuke'; target: TargetRef; from?: LonLat };
    'mil.setTactical': { battle: BattleId; active: boolean };
    'mil.applyTacticalResult': { result: TacticalOutcome };
    'mil.rename': { formation: FormationId; name: string };
    /** `officer: null` removes the commander (the automatic assignment fills the post later). */
    'mil.assignCommander': { formation: FormationId; officer: string | null };
  }
  interface EventMap {
    'mil.battleStarted': { battle: BattleId; province: ProvinceId | null; pos: LonLat; attackerCountries: CountryId[]; defenderCountries: CountryId[] };
    'mil.battleEnded': {
      battle: BattleId; province: ProvinceId | null; pos: LonLat; winner: 'attackers' | 'defenders' | 'draw';
      attackerCountries: CountryId[]; defenderCountries: CountryId[];
      casualties: { attackers: number; defenders: number; byCountry: Record<CountryId, number> };
    };
    'mil.provinceOccupied': { province: ProvinceId; by: CountryId; from: CountryId; owner: CountryId; capital: boolean };
    'mil.formationDestroyed': { formation: FormationId; country: CountryId; pos: LonLat; name?: string; battle?: BattleId | null };
    'mil.formationCreated': { formation: FormationId; country: CountryId };
    'mil.unitProduced': { country: CountryId; template: UnitTemplateId; formation: FormationId | null };
    'mil.strike': {
      attacker: CountryId; defender: CountryId | null; weapon: string; target: TargetRef; pos: LonLat;
      intercepted: boolean; damage: number;
    };
    'mil.missileLaunched': { flight: number; attacker: CountryId; weapon: 'cruise' | 'ballistic' | 'nuke'; from: LonLat; to: LonLat; eta: number };
    'mil.nukeDetonated': { attacker: CountryId; defender: CountryId | null; country: CountryId; targetCountry: CountryId | null; pos: LonLat; province: ProvinceId | null; killedEstimate: number };
    'mil.rebelsSpawned': { province: ProvinceId; country: CountryId; formation: FormationId };
    'mil.rebelsDefeated': { province: ProvinceId; country: CountryId };
    'mil.rebelsHold': { province: ProvinceId; country: CountryId };
    'mil.officerFell': { officer: string; country: CountryId; fate: 'wounded' | 'captured' | 'killed' };
    'mil.generalsPlot': { country: CountryId; officer: string };
  }
  interface MilitaryApi {
    /** Fraction 0..1 of the country's port capacity under enemy blockade. */
    blockadeRatio(c: CountryId): number;
    /** Whether `viewer` sees the formation (own, allied, or inside vision/radar range). */
    visibleTo(viewer: CountryId, f: FormationId): boolean;
    stock(c: CountryId): StockState;
    battleForces(b: BattleId): import('./tactical').BattleForces | null;
    officer(id: string): OfficerView | null;
    /** Officers of a country (all statuses), best first. */
    officers(c: CountryId): OfficerView[];
    commanderOf(f: FormationId): OfficerView | null;
    /** 0..100 population support for the war effort. */
    warSupport(c: CountryId): number;
    /** Sends `c`'s land troops out of `host`'s territory (where they have no access) back home; returns how many left. */
    withdraw(c: CountryId, host: CountryId): number;
    /** Peace term on `c`'s captured officers: freed, left in prison or executed. Returns how many. */
    prisoners(c: CountryId, fate: 'return' | 'keep' | 'execute'): number;
    /** Peace term (purge): `c`'s top `n` active officers are tried and executed. Returns how many. */
    executeLeaders(c: CountryId, n: number): number;
    /** Peace term: demobilises about `frac` of `c`'s land army; returns the share removed. */
    disarm(c: CountryId, frac: number): number;
    /** Local weather (fronts + season); `hours` defaults to now. */
    weather(lon: number, lat: number, hours?: number): import('./weather').Weather;
  }
  /** Stable view of an officer (also an AI feature source). Skills are effective values (base + experience). */
  interface OfficerView {
    id: string; country: CountryId; name: string; domain: Domain;
    rank: number; rankKey: string;
    attack: number; defense: number; logistics: number; maneuver: number;
    traits: string[]; experience: number; loyalty: number;
    status: 'active' | 'wounded' | 'captured' | 'dead';
    formation: FormationId | null; battles: number; wins: number;
    history: { hours: number; code: string; arg?: string }[];
    /** Neutral-condition multipliers: attack, defense, speed, morale resilience. */
    mods: { attack: number; defense: number; speed: number; morale: number };
  }
  interface FormationView {
    /** Moving with an attack order. */
    attack?: boolean;
    /** Enemy formation being chased (ground) or struck (aircraft). */
    target?: FormationId;
    /** 0..1 fraction of the route covered, when moving. */
    routeProgress?: number;
    carriedBy?: FormationId | null;
    rebel?: boolean;
    commander?: OfficerView | null;
    /** 0..1 (1 = exhausted). */
    fatigue?: number;
    /** Equipment readiness 0..1. */
    readiness?: number;
    /** Local weather summary. */
    weather?: { kind: string; tempC: number; precip: number; mud: number; visKm: number; ceilingM: number; off: number; air: number };
  }
  interface BattleView {
    kind?: 'land' | 'naval';
    casualties?: Record<CountryId, number>;
  }
}

export type { BattleId, BattleView, FormationView };
