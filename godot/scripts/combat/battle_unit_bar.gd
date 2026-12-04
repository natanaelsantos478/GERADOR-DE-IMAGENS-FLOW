class_name BattleUnitBar
extends PanelContainer
## A scrollable roster: every unit remains reachable at any army size and viewport width.
const H := 238.0
var commander: Commander
var _grid: HFlowContainer
var _search: LineEdit
var _tabs: OptionButton
var _summary: Label
var _cards := {}
var _timer := 0.0
var _filter := "Todas"
const GROUPS := ["Todas", "Infantaria", "Blindados", "Apoio", "Aéreo", "Reconhecimento"]

func _ready() -> void:
 mouse_filter = Control.MOUSE_FILTER_STOP
 var style := StyleBoxFlat.new()
 style.bg_color = Color(0.035, 0.065, 0.1, 0.96)
 style.border_color = Color(0.22, 0.39, 0.5)
 style.set_border_width_all(1)
 style.set_content_margin_all(10)
 style.set_corner_radius_all(8)
 add_theme_stylebox_override("panel", style)
 var body := VBoxContainer.new()
 add_child(body)
 var header := HBoxContainer.new()
 body.add_child(header)
 _summary = Label.new()
 _summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
 _summary.add_theme_font_size_override("font_size", 16)
 header.add_child(_summary)
 _tabs = OptionButton.new()
 for group in GROUPS: _tabs.add_item(group)
 _tabs.item_selected.connect(func(i): _filter = GROUPS[i]; _refresh(true))
 header.add_child(_tabs)
 _search = LineEdit.new()
 _search.placeholder_text = "Buscar unidade"
 _search.custom_minimum_size.x = 180
 _search.text_changed.connect(func(_text): _refresh(true))
 header.add_child(_search)
 var orders := HFlowContainer.new()
 body.add_child(orders)
 var defs := [["all","Todas"],["move","Mover"],["attack","Atacar / apoiar"],["hold","Manter posição"],["retreat","Retirar"],["ai","IA"],["focus","Focar (F)"],["take","Controlar (T)"],["runway","Decolar em pista (opcional)"],["map","Mapa (M)"]]
 for action in defs:
  var button := Button.new()
  button.text = action[1]
  button.pressed.connect(func(): commander.issue_action(action[0]))
  orders.add_child(button)
 var scroll := ScrollContainer.new()
 scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
 scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
 scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
 body.add_child(scroll)
 _grid = HFlowContainer.new()
 _grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
 _grid.add_theme_constant_override("h_separation", 6)
 _grid.add_theme_constant_override("v_separation", 6)
 scroll.add_child(_grid)
 _refresh(true)

func _process(dt: float) -> void:
 _timer -= dt
 if _timer <= 0:
  _timer = 0.25
  _refresh(false)

func _group(unit) -> String:
 if unit is Squad: return "Reconhecimento" if unit.recon else "Infantaria"
 if unit is Tank: return "Blindados"
 if unit is SupportUnit:
  if unit.kind in ["radar","drone_recon"]: return "Reconhecimento"
  return "Aéreo" if unit.airborne() else "Apoio"
 return "Aéreo"

func _refresh(_force: bool) -> void:
 if not is_instance_valid(_grid): return
 var own := commander.units()
 _summary.text = "%d unidades  •  %d selecionadas  •  %s" % [own.size(), commander.sel.size(), "MOVER" if commander.command_mode == "move" else "ATACAR / APOIAR"]
 var live := {}
 for unit in own:
  var key: int = unit.get_instance_id()
  live[key] = true
  var button: Button
  if not _cards.has(key):
   button = Button.new()
   button.custom_minimum_size = Vector2(196, 72)
   button.add_theme_font_size_override("font_size", 15)
   button.alignment = HORIZONTAL_ALIGNMENT_LEFT
   button.clip_text = true
   button.pressed.connect(func(): commander._pick(unit, Input.is_key_pressed(KEY_CTRL)))
   button.gui_input.connect(func(e): 
    if e is InputEventMouseButton and e.pressed and e.double_click: commander.focus_selection())
   _grid.add_child(button)
   _cards[key] = button
  button = _cards[key]
  var name: String = commander._name(unit)
  var group := _group(unit)
  button.visible = (_filter == "Todas" or _filter == group) and (_search.text.is_empty() or name.to_lower().contains(_search.text.to_lower()))
  var status := ""
  if unit is Squad: status = "%d soldados • %s" % [unit.alive().size(), Squad.MODE_NAMES[unit.mode]]
  elif unit is Tank: status = "Blindado • %d%%" % int(commander.health(unit) * 100)
  else: status = unit.status()
  button.text = name + "\n" + status
  button.tooltip_text = name + "\n" + status + "\nClique seleciona · Ctrl adiciona · Duplo clique focaliza"
  button.modulate = Color(0.55, 0.88, 1.0) if commander.sel.has(unit) else Color.WHITE
 for key in _cards.keys():
  if not live.has(key):
   _cards[key].queue_free()
   _cards.erase(key)

