# Jetpack — je persoonlijke ontdekkingskompas

Jetpack helpt je om op eigen kracht nieuwe plekken te ontdekken. Op weg naar huis zie je dat een straat achter het kanaal nog wit is op je kaart. Je kiest zelf of je vandaag de brug oversteekt. Ook als je dat pas volgend jaar doet, blijft alles wat je eerder ontdekte van jou.

Het doel is persoonlijke groei door beweging en nieuwsgierigheid, zonder ranglijst, verplichte route of dagelijkse reeks. Wandelen, fietsen, rollen of varen: de bedoeling is zonder auto, de gebruiker bepaalt zelf welke verplaatsingen meetellen. De kaart begint leeg, zonder historische import.

## Twee onafhankelijke kaarten

- **Sector** — grote zeshoek, beoogde schaal van een Squadrat.
- **Spark** — kleine zeshoek, beoogde schaal van een Squadratinho. Geen fijnere laag.
- **Galaxy** — voorstel naar analogie van een Yard: de grootste aaneengesloten kern op één kaart. Een cel hoort bij de kern als zijzelf en al haar directe buren bezocht zijn. Alleen gedeelde zijden verbinden kerncellen. We berekenen een Sector Galaxy en een Spark Galaxy apart. Een smalle verbinding kan dus twee bezochte gebieden verbinden zonder hun kernen te verbinden. Een Galaxy is geen derde schaalniveau.

Een bezochte Sector hoeft niet gevuld te zijn met Sparks. Beide kaarten volgen de oorspronkelijke track, niet elkaars cellen. De exacte rastermaten en de Galaxy-definitie zijn nog te bevestigen.

## Eerste versie: zelfstandig op iPhone

1. Start, pauzeer, hervat en stop handmatig. Geen automatische pauze. Buiten een actieve opname telt beweging niet mee.
2. Bewaar de track lokaal. Verbind opeenvolgende geldige gps-punten binnen hetzelfde ononderbroken traject. Elke cel die de lijn raakt telt mee, ook aan een rand of hoek en zonder meetpunt in die cel. Trek geen lijn over een pauze of tussen ritten. Nog te bepalen: wanneer signaalverlies een segment onderbreekt.
3. Toon op de gekozen laag de dichtstbijzijnde onbekende cel, ook achter je. Selecteer op hemelsbrede afstand tot de rand; wijs naar het middelpunt. Toon daarnaast een kleine honingraatkaart. De pijl is geen routeadvies.
4. Bewaar voortgang offline, ook na herstart. Synchroniseer periodiek zodra er verbinding is. Bewaar originele tracks permanent op de server en toon beide kaarten privé. Een herhaalde upload mag geen dubbele rit opleveren.

## Eerste praktijktest

Loop zonder internet een blokje om. Passeer een Spark tussen twee meetpunten, pauzeer, verplaats je en hervat. Controleer dat de eerste Spark telt maar de sprong tijdens de pauze niet. Herstart offline, synchroniseer daarna tweemaal en vergelijk beide kaarten met de server.

## Vervolgrichting

De app werkt zonder hardware. Een ESP32-S3 kan via Bluetooth en de iPhone synchroniseren; de zelfstandige LilyGO-variant via mobiele data. Laat alle clients dezelfde voorbeeldtracks verwerken. Test vooral randen, hoeken, pauzes en overlappende ritten. Gebruik synthetische testtracks in Git, nooit persoonlijke locatiegegevens.

## Technische keuzes

Eén repository voor de iOS-app, gedeelde Swift-code, de Hummingbird-API en de firmware. De server gebruikt PostgreSQL met PostGIS. Het raster kiezen we na een schaalvergelijking in Groningen. Dit document beschrijft het ontwerp; er is nog geen werkende release.

## Woordenlijst

Een **Mission** is één opgenomen tocht. Een **Island** is een aaneengesloten groep bezochte cellen op één schaal, ook zonder volledig omringde kern. Je **Universe** is je hele persoonlijke kaart op beide schalen. De broncode is openbaar, je tracks zijn dat niet.
