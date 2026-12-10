# Fontes — rios e barragens

| arquivo | fonte | URL | licença |
|---|---|---|---|
| rivers.json | HydroRIVERS v1.0 (HydroSHEDS v1, WWF): trechos com vazão média de 50 m³/s ou mais (`DIS_AV_CMS`), juntados em cursos de confluência a confluência (`NEXT_DOWN`), traçado Douglas-Peucker ~0,9 km, coordenadas inteiras em milésimos de grau relativas à anterior. Gerado por `tools/data-osm/12_rivers.py`. | https://www.hydrosheds.org/products/hydrorivers | HydroSHEDS License Agreement (uso comercial integrado ao produto, com EULA e atribuição) |
| dams.json | Barragens de `facilities.json` (Overture Maps, base/infrastructure `class=dam`), 0,3 km ou mais. Gerado por `tools/data-osm/11_dams.py`. | ver SOURCES.osm.md | ODbL-1.0 |

## Atribuição obrigatória (HydroSHEDS License Agreement, Exhibit B)

This product Meridiano — Comando Global incorporates data from the HydroSHEDS version 1 database which is © World Wildlife Fund, Inc. (2006-2022) and has been used herein under license. WWF has not evaluated the data as altered and incorporated within Meridiano — Comando Global, and therefore gives no warranty regarding its accuracy, completeness, currency or suitability for any particular purpose. Portions of the HydroSHEDS v1 database incorporate data which are the intellectual property rights of © USGS (2006-2008), NASA (2000-2005), ESRI (1992-1998), CIAT (2004-2006), UNEP-WCMC (1993), WWF (2004), Commonwealth of Australia (2007), and Her Royal Majesty and the British Crown and are used under license. The HydroSHEDS v1 database and more information are available at https://www.hydrosheds.org.

The scientific citation for the HydroSHEDS version 1 database is:
Lehner, B., Verdin, K., Jarvis, A. (2008): New global hydrography derived from spaceborne elevation data. Eos, Transactions, AGU, 89(10): 93-94.

HydroRIVERS: Lehner, B., Grill G. (2013). Global river hydrography and network routing: baseline data and new approaches to study the world's large river systems. Hydrological Processes, 27(15): 2171–2186. https://doi.org/10.1002/hyp.9740
