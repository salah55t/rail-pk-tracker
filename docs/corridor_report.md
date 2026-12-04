# Corridor validation report
- Generated (UTC): 2026-12-03T23:57:08+00:00
- Source: OpenStreetMap via Overpass API (railway=rail, usage=main; service sidings excluded). Endpoints tried in order; first OK used.
- BBox: (35.95, 3.3, 36.8, 6.05)
- Corridor length: **334.22 km**, 3134 vertices. Connectivity is guaranteed by construction: the path is a Dijkstra chain over ways sharing nodes, so there are NO fabricated bridging segments. Long straight inter-vertex distances are normal OSM way geometry.
- Path resolved by Dijkstra shortest path: branch lines (Bejaia, Tizi Ouzou) automatically excluded because they are not on the shortest Réghaïa→Tadjenant path.
- Anchor Réghaïa: OSM station node (36.7355344, 3.3407315), verified in query.
- Anchor Tadjenant: OSM station node (36.1121609, 5.9844085)

## Known real stations missing from OSM (left out, never fabricated)

The following stations are on the real Algiers-Constantine line but have no `railway=station|halt` node in OSM at generation time; they are excluded from assets/stations.json (VERIFY against SNTF, or add them to OSM and re-run): Beni Amrane, El Eulma

## Station sequence check

| Expected | Found on corridor | PK (m from Réghaïa) |
|---|---|---|
| Reghaia | Reghaïa (OSM 703255654) | 4 |
| Thenia | Thénia (OSM 253168995) | 22350 |
| Beni Amrane | NOT FOUND (VERIFY) | - |
| Lakhdaria | Lakhdaria (OSM 3476405645) | 45574 |
| Bouira | Bouira (OSM 2107688995) | 91251 |
| Beni Mansour | Beni Mansour (OSM 4591160957) | 139583 |
| Mansoura | Mansourah (OSM 3781025575) | 177425 |
| Bordj Bou Arreridj | Bordj Bou Arreridj (OSM 3841802203) | 205436 |
| Setif | Sétif (OSM 660203698) | 275735 |
| El Eulma | NOT FOUND (VERIFY) | - |
| Tadjenant | Tadjenant (OSM 3900624365) | 334221 |

## All stations mapped within 2 km of the line

| PK (m) | name | name:ar | name:fr | offset m |
|---|---|---|---|---|
| 4 | Reghaïa | الرغاية | Reghaïa | 4.0 |
| 7450 | Boudouaou | بودواو | Boudouaou | 5.1 |
| 10129 | Corso | قورصو | Corso | 1.1 |
| 13942 | Boumerdès | بومرداس | Boumerdès | 18.2 |
| 17467 | Tidjellabine | تيجلابين | Tidjelabine | 2.0 |
| 22350 | Thénia | الثنية | Thénia | 3.1 |
| 28974 | Souk el Had | سوق الاحد | Souk el Had | 0.0 |
| 35848 | عمال |  | Ammal | 0.0 |
| 45574 | Lakhdaria | الأخضرية | Lakhdaria | 5.6 |
| 56153 | Kadiria | القادرية | Kadiria | 3.3 |
| 67093 | Aomar | عمر | Aomar | 3.1 |
| 91251 | Bouira | البويرة | Bouira | 8.1 |
| 118770 | El Adjiba | العجيبة | El Adjiba | 1.4 |
| 130144 | Ahnif |  | Ahnif | 2.4 |
| 139583 | Beni Mansour | بني منصور | Beni Mansour | 2.6 |
| 153418 | Ouled Sidi Brahim | سيدي براهيم | Ouled Sidi Brahim | 2.0 |
| 168649 | El Mehir | المهير | El Mehir | 4.0 |
| 177425 | Mansourah | منصورة | Mansourah | 3.6 |
| 193614 | El Achir |  | El Achir | 4.5 |
| 205436 | Bordj Bou Arreridj | برج بوعريريج | Bordj Bou Arreridj | 9.3 |
| 213071 | El Anasser | العناصر | El Anasser | 3.6 |
| 219424 | Guemmour |  | Guemmour | 3.8 |
| 231269 | Ain Tassera | عين تاسرة | Ain Tassera | 0.0 |
| 238807 | Tixter | تكستار | Tixer | 2.3 |
| 250685 | Hammam Ouled Yelles | حمام اولاد يلس | Hammam Ouled Yelles | 0.0 |
| 263962 | Mezloug | مزلوڨ | Mezloug | 0.0 |
| 275735 | Sétif | سطيف | Sétif | 0.0 |
| 321100 | Bir El Arch | بئر العرش | Bir El Âarch | 0.0 |
| 334221 | Tadjenant | تاجنانت | Tadjenant | 3.4 |

PK origin = Réghaïa (relative chainage). Real SNTF absolute PKs can be restored by setting `pk_offset_m` in app settings (VERIFY against SNTF tables).