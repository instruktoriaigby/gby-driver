# gby-driver
GBY App

## Vietinė peržiūra

Šiame projekte „VS Code Live Server“ failų pakeitimai neperkrauna naršyklės. Jei serveris jau veikia, vieną kartą sustabdykite ir vėl paleiskite „Live Server“. Išsaugoję pildomą formą, atnaujintą programos versiją atverkite naršyklėje paspausdami **Ctrl+R**.

## Užbaigto reiso patvirtinimas

Per „Supabase“ **SQL Editor → New query** vieną kartą paleiskite [`20261203001300_journey_report_approval.sql`](supabase/migrations/20261203001300_journey_report_approval.sql) ir paskelbkite programos failus. Kol vairuotojas reiso neuždarė, ataskaitos būsena **Neuždaryta**. Užbaigus reisą ji tampa **Nepatvirtinta**. To parko instruktorius arba administratorius, išsaugojęs reiso duomenis ir priedus, gali spustelėti **Patvirtinti ataskaitą** reiso lango apačioje. Būsena tampa **Patvirtinta**. Anksčiau užbaigtos ataskaitos be patvirtinimo rodomos kaip **Nepatvirtinta**.

## Įpilto ir sunaudoto kuro kiekiai

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203001200_journey_fuel_purchased_override.sql`](supabase/migrations/20261203001200_journey_fuel_purchased_override.sql) ir paskelbkite programos failus. Skiltyje **Redaguoti reisą** galima pataisyti įpilto kuro kiekį litrais. Išvalius lauką, kiekis vėl sumuojamas iš kuro išlaidų įrašų.

Bendras sunaudoto kuro kiekis lygus įpiltam kiekiui ir pradiniam likučiui, atėmus pabaigos likutį ir pridėjus įrašytą pavogto kuro kiekį. Pagal šį bendrą kiekį apskaičiuojamos faktinės sąnaudos.

## Kilometrų priedo koregavimas ir eksporto laukai

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203001100_journey_distance_bonus_override.sql`](supabase/migrations/20261203001100_journey_distance_bonus_override.sql) ir paskelbkite programos failus. Skiltyje **Reiso priedai** galima įvesti kilometrų priedą eurais. Palikus lauką tuščią, suma skaičiuojama automatiškai. Įrašytas 0 € yra rankinė korekcija.

Pasirinkus PDF arba CSV eksportą, lange **Ataskaitos laukai** pažymėkite, kuriuos laukus įtraukti. Pasirinktų reisų PDF atskirai galima rinktis reiso duomenis ir pirkimų lentelės stulpelius.

## Ekotarifo koregavimas ir kilometrų priedas

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203001000_journey_bonus_rules.sql`](supabase/migrations/20261203001000_journey_bonus_rules.sql) ir paskelbkite programos failus. Skiltyje **Reiso priedai** galima įvesti rankinį dienos ekotarifą. Išvalius lauką taikomas automatinis parko tarifas. Ankstesnės nulinės reikšmės laikomos numatytąja verte, o kitos rankinės reikšmės perkeliamos kaip korekcijos.

Vilkikų parke, kai ekobalas mažesnis nei 60, taikomas −3 EUR tarifas už dieną. Automatinis šio ekobalo tarifas autovežių parke yra 0 EUR. Kilometrų norma yra 2 750 km per septynias reiso dienas, proporcingai perskaičiuojama pagal dienų skaičių. Už viršytą normą mokama 0,10 EUR už kilometrą.

## Kuro sąnaudos ir ekopriedis

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000900_journey_actual_fuel_consumption.sql`](supabase/migrations/20261203000900_journey_actual_fuel_consumption.sql) ir paskelbkite programos failus. Faktinės sąnaudos skaičiuojamos iš bendrų kuro likučių, įpilto bei pavogto kuro ir nuvažiuoto atstumo. Skirtumas rodo borto kompiuterio sąnaudas atėmus faktines.

Užbaigto reiso ekopriedis apskaičiuojamas pagal parko tarifą arba įvestą korekciją ir reiso darbo dienų skaičių. Autovežiams ties 85 ir 90 balų ribomis taikomas atskiras „Mercedes-Benz“ tarifas. Už 100 balų taikomas aukščiausias parko piniginis tarifas.

## Pavogto kuro kiekis

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000800_journey_stolen_fuel_liters.sql`](supabase/migrations/20261203000800_journey_stolen_fuel_liters.sql) ir paskelbkite programos failus. Skiltyje **Redaguoti įvykių skaičių** įrašius bent vieną kuro vagystę, reikia nurodyti bendrą pavogto kuro kiekį litrais. Kiekis rodomas reiso suvestinėje ir ataskaitose.

## Borto kompiuterio sąnaudos ir ekobalas

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000700_journey_finish_metrics_permissions.sql`](supabase/migrations/20261203000700_journey_finish_metrics_permissions.sql) ir paskelbkite programos failus. Vairuotojas uždarydamas reisą įveda odometro rodmenį ir kuro likučius. Borto kompiuterio sąnaudas ir ekobalą gali įrašyti administratorius arba reiso parko instruktorius.

## Reiso įvykių redagavimo teisės

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000600_journey_incident_edit_permissions.sql`](supabase/migrations/20261203000600_journey_incident_edit_permissions.sql) ir paskelbkite programos failus. Kuro vagysčių, eismo įvykių ir krovinio defektų skaičius gali keisti administratorius arba to parko instruktorius. Vairuotojas šiuos skaičius mato reiso suvestinėje.

## Reiso uždarymas laukiant tvirtinimo

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000500_journey_close_pending_approval.sql`](supabase/migrations/20261203000500_journey_close_pending_approval.sql) ir paskelbkite programos failus. Vairuotojas gali uždaryti prasidėjusį reisą, kol pradžios išimtis arba išlaidos laukia sprendimo. Po uždarymo išimtį tebėra galima peržiūrėti, o kompensacija apskaitoje rodoma tik patvirtinus išlaidą ar baudą.

## Reiso pradžios data

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000400_journey_start_handover_date.sql`](supabase/migrations/20261203000400_journey_start_handover_date.sql) ir paskelbkite atnaujintus programos failus. Įprastai pradžiai programa įrašo ankstesnio to paties vilkiko reiso pabaigos datą. Jei tai pirmas vilkiko reisas, įprastai pradžiai galima pasirinkti ir praėjusį sekmadienį. Išimties data turi būti ankstesnio reiso pabaigos dieną arba vėliau. Jeigu ankstesnio reiso pabaigos data įrašyta netiksliai, atidarykite uždarytą reisą ir spauskite **Reiso pabaiga**. Redagavimo teisę turinčiai paskyrai mygtukas atveria lauką **Reiso pabaigos data ir laikas**.

## Reisų lentelė, PDF ir tvirtinimo nuorodos

1. Atnaujinkite [`journey-approval-mail` funkciją](supabase/functions/journey-approval-mail/index.ts) tame pačiame „Supabase“ projekte. Funkcijos `JOURNEY_APPROVAL_APP_URL` reikšmė turi būti viešas GBY programos HTTPS adresas, kurį gali atverti vadybininkai.
2. Jei ankstesnės [laiškų eilės](supabase/migrations/20261130001000_journey_approval_email.sql) ir [vadybininko pasirinkimo](supabase/migrations/20261130001100_journey_cash_manager.sql) migracijos jau pritaikytos, per **SQL Editor → New query** paleiskite tik visą naujo failo [`20261203000200_journey_list_and_manager_mail.sql`](supabase/migrations/20261203000200_journey_list_and_manager_mail.sql) turinį.
3. Paskelbkite programos failus. Skiltyje **Reisai** filtruokite lentelę pagal stulpelius. PDF formavimui pažymėkite atskirus reisus arba visus, kuriuos apima dabartiniai filtrai. CSV eksportuoja pažymėtus reisus arba visus išfiltruotus reisus, kai pažymėjimų nėra.
4. Skiltyje **Išlaidų ir baudų tvirtinimas** prie laukiančio įrašo spauskite **Siųsti vadybininkui**, pasirinkite vadybininką ir išsiųskite prašymą. Laiškus siunčia esama [laiškų eilės „Cron“ užduotis](supabase/functions/journey-approval-mail/schedule.sql). Vadybininkas atveria laiško nuorodą, prisijungia ir išsaugo sprendimą prie to įrašo. Atidarytame Kelionės lapų lange tvirtinimo žymos ir siuntimo būsenos tikrinamos kas 15 sekundžių.

Automatinių laiškų gavėjui ir suvestinėms pritaikykite [laiškų migraciją](supabase/migrations/20261217000000_journey_mail_summaries.sql) ir atnaujinkite `journey-approval-mail` funkciją. Automatiniams pranešimams lentelėje `journey_approval_notification_recipients` turi būti vienas gavėjas su `receives_copy = true`. Kuro normą l/100 km galima nustatyti per `JOURNEY_TRUCK_FUEL_NORM_L100` ir `JOURNEY_CAR_TRANSPORTER_FUEL_NORM_L100`. Laiškas atskirai rodo faktines ir borto kompiuterio sąnaudas.

## Uždarytų reisų perdavimas buhalterijai

Pritaikykite [ataskaitų paketų migraciją](supabase/migrations/20261216000000_journey_payroll_documents.sql), iš projekto šaknies įdiekite atnaujintą `journey-approval-mail` funkciją per „Supabase CLI“ ir paskelbkite programos failus. Funkcija naudoja esamus SMTP nustatymus ir siuntimo eilę tikrinančią „Cron“ užduotį. Funkcijos diegimo metu kartu įkeliami bendri CSV ir ataskaitų šablonai iš `pages/js`.

- **Vilkikų parkas.** Vairuotojas pradėdamas reisą pasirenka vadybininką. Pažymėkite iki 100 uždarytų reisų, sukurkite paketą ir atsisiųskite pildymo lentelę (.xlsx). Vadybininkai be GBY Driver paskyros pasiskirsto eilutes, įrašo dienos tarifą, ADR ir vadybininko priedus bei nurodo, kurias patvirtintas eismo įvykių baudas išskaičiuoti. Grąžintą failą įkelkite į tą patį paketą, peržiūrėkite reisų sąrašą ir spauskite **Pateikti sistemoje**. Paketo kūrėjas ir administratorius pagal parko teises gali atsisiųsti buhalterijos CSV su pateiktomis sumomis. CSV bazinė suma lygi dienos tarifui, padaugintam iš darbo dienų.
- **Autovežių parkas.** Pažymėkite uždarytus reisus ir pasirinkite **Siųsti CSV ir ataskaitas**. Pasirinktais adresais išsiunčiama CSV suvestinė ir spausdinamos HTML ataskaitos.

Prieš paskelbdami programos failus pritaikykite [bendro paketo](supabase/migrations/20261216000300_journey_shared_payroll.sql), [vairuotojo žymos](supabase/migrations/20261216000400_journey_driver_conduct.sql), [Excel lentelės importo](supabase/migrations/20261216000500_journey_payroll_workbook.sql) ir [pateiktų ataskaitų](supabase/migrations/20261216000600_journey_payroll_submitted_reports.sql) migracijas.

### Išlaidos arba baudos ištrynimas

Per „Supabase“ **SQL Editor → New query** paleiskite [`20261203000300_journey_delete_expense.sql`](supabase/migrations/20261203000300_journey_delete_expense.sql) ir paskelbkite atnaujintus programos failus. Atidarykite **Redaguoti išlaidą arba baudą → Ištrinti įrašą** ir patvirtinkite veiksmą. Trynimui taikomos tos pačios parko ir reiso teisės kaip redagavimui.

## Testo rezultatų importas iš „Google Sheets“ per „Power Automate“

„Power Automate“ paima naują atsakymo eilutę iš „Google Sheets“ ir perduoda balą į GBY užduotį. Jei jūsų srautas iš tos pačios eilutės jau siunčia el. laišką, po laiško veiksmo pridėkite vieną **HTTP** veiksmą.

### 1. Paruoškite „Supabase“

1. Projekte `mpinqqikfmzwionkynxh` atidarykite **SQL Editor → New query**. Jei pirmoji [užduočių migracija `20261203000000`](supabase/migrations/20261203000000_task_google_sheets.sql) jau paleista, pereikite prie naujos migracijos. Pirmą kartą diegdami paleiskite abu SQL failus eilės tvarka, kiekvieną atskiroje užklausoje.
2. Įklijuokite ir paleiskite visą [`20261203000100_task_google_sheets_import.sql`](supabase/migrations/20261203000100_task_google_sheets_import.sql) turinį. Ši migracija išjungia ankstesnį rezultatų eksportą į skaičiuoklę, jei jis buvo įjungtas.
3. Atidarykite **Edge Functions → Secrets** ir sukurkite `TASK_SHEETS_IMPORT_SECRET` su nauja atsitiktine slapta reikšme. Tą pačią reikšmę įrašysite „Power Automate“ HTTP antraštėje. [„Supabase Secrets“ instrukcija](https://supabase.com/docs/guides/functions/secrets)
4. Įdiekite arba atnaujinkite funkciją `task-google-sheets`, į redaktoriaus `index.ts` įklijavę visą [funkcijos kodą](supabase/functions/task-google-sheets/index.ts). Funkcijos **Details** skiltyje išjunkite JWT tikrinimą. Funkcija patikrina `x-task-sheets-secret` antraštę. [Funkcijos diegimas](https://supabase.com/docs/guides/functions/quickstart-dashboard) · [JWT nustatymas](https://supabase.com/kb/troubleshooting/edge-function-401-error-response)

### 2. Susiekite GBY užduotį su atsakymų lapu

Paskelbkite atnaujintus programos failus. Skaičiuoklėje atverkite skirtuką, kuriame kaupiami testo atsakymai, pvz., **Eismo įvykiai1**. Nukopijuokite visą naršyklės adresą su `gid`. GBY programoje kaip administratorius pasirinkite **Užduotys → Prijungti „Google Sheets“** prie atitinkamos testo užduoties ir įklijuokite adresą.

### 3. Pridėkite HTTP veiksmą tame pačiame „Power Automate“ sraute

Atverkite srautą, kuris skaito atsakymų eilutę. Pridėkite **HTTP** veiksmą toje pačioje šakoje arba tame pačiame **Apply to each** cikle, kuriame formuojamas laiškas. HTTP yra „Power Automate Premium“ veiksmas. Jei laišką siunčia kita sistema, „Power Automate“ srautui rinkitės **Recurrence** ir **Google Sheets → Get rows**, tada apdorokite kiekvieną naują eilutę. [„Google Sheets“ jungtis](https://learn.microsoft.com/en-us/connectors/googlesheet/) · [„Power Automate“ licencijavimas](https://learn.microsoft.com/power-automate/error-reference)

| HTTP veiksmo laukas | Reikšmė |
| --- | --- |
| Method | `POST` |
| URI | `https://mpinqqikfmzwionkynxh.supabase.co/functions/v1/task-google-sheets` |
| Header `Content-Type` | `application/json` |
| Header `x-task-sheets-secret` | Reikšmė, išsaugota kaip `TASK_SHEETS_IMPORT_SECRET` |

```json
{
  "sheet_url": "https://docs.google.com/spreadsheets/d/JUSU_FAILO_ID/edit#gid=123456",
  "submitted_at": "2026-11-27 12:54",
  "score": "10",
  "driver_name": "Vairuotojo vardas pavardė"
}
```

Į `sheet_url` įrašykite tą pačią atsakymų lapo nuorodą kaip GBY. Pavyzdines `submitted_at`, `score` ir `driver_name` reikšmes pakeiskite dinaminiais tos pačios „Google Sheets“ eilutės laukais **Timestamp**, **Score** ir **Имя, Фамилия**. Klausimų ir atsakymų laukų į HTTP užklausą nedėkite. Laikas be laiko juostos skaitomas Lietuvos laiku. Jei srautas jau grąžina UTC, perduokite ISO formatą su `Z`.

Po testo atnaujinkite GBY užduočių sąrašą. Prie užduoties turi matytis importuotas balas ir, jei užduotis dar atvira, būsena **Reikia patvirtinti**. Rezultatas bus siūlomas balo laukelyje tvirtinant testą. Užbaigtoms užduotims naujesnis importuotas balas rodomas atskirai nuo jau patvirtinto įvertinimo.

Srauto vykdymo istorijoje `imported` reiškia, kad rezultatas įrašytas, o `unchanged` reiškia pakartotinį arba senesnį įrašą. Jei gaunate `task_not_found`, patikrinkite lapo nuorodą, ar užduotis sukurta iki testo pateikimo, ir ar vardas bei pavardė sutampa su GBY profiliu. Jei gaunate `ambiguous_task`, patikrinkite, ar tas pats atsakymų lapas nesusietas su keliomis atviromis to paties vairuotojo testo užduotimis.

## Kelionės lapo redagavimo ir „Fleethand“ diegimas

1. Pirmą kartą diegdami Kelionės lapo administratoriaus redagavimą, po keturių `20261123*` Kelionės lapo migracijų per „Supabase SQL Editor“ paleiskite [`20261124000000_journey_admin_edit.sql`](supabase/migrations/20261124000000_journey_admin_edit.sql).
2. „Supabase“ Edge Function Secrets nustatykite `FLEETHAND_API_KEY` ir `FLEETHAND_EXTERNAL_ID` (projekto identifikatorius `19803`). Raktas laikomas funkcijos serverio aplinkoje. [Supabase instrukcija](https://supabase.com/docs/guides/functions/secrets)
3. Iš projekto katalogo įdiekite funkciją į tą patį „Supabase“ projektą, kurį naudoja programa.

   ```sh
   supabase functions deploy journey-fleethand --project-ref mpinqqikfmzwionkynxh
   ```

4. Paskelbkite programos failus. Prisijungę kaip administratorius, Kelionės lape pasirinkite reisą, atidarykite redagavimą ir paspauskite **Gauti „Fleethand“ duomenis**. Patikrinkite redagavimo teises prisijungę ir kaip vairuotojas.

Ekologinio vairavimo ataskaita apima pasirinktas kalendorines dienas. Paskutinis odometro rodmuo rodomas kartu su matavimo laiku. Reiso laukams pakeisti administratorius išsaugo formą.

Reiso laikotarpio patikra lygina pradžios ir pabaigos odometro rodmenis bei jų skirtumą. Laikotarpio suminį atstumą ir „Fleethand“ kuro rodmenį programa pateikia atskirai. Norėdami atnaujinti anksčiau įdiegtą funkciją, „Supabase“ **Edge Functions → journey-fleethand** redaktoriuje pakeiskite `index.ts` turinį [nauja funkcijos versija](supabase/functions/journey-fleethand/index.ts), spauskite **Deploy updates** ir paskelbkite programos failus.

## Asmeninių išlaidų tvirtinimas

1. Tame pačiame „Supabase“ projekte, pritaikę administratoriaus redagavimo migraciją, per **SQL Editor** paleiskite [asmeninių išlaidų tvirtinimo migraciją](supabase/migrations/20261124000100_journey_expense_approval.sql).
2. Paskelbkite programos failus. Kelionės lape instruktoriai matys savo parko tvirtinimo eilę.
3. Vadybininkui, turinčiam aktyvią programos paskyrą, administratorius atidaro **Nustatymai → Vadybininkų valdymas**, prie atitinkamo vadybininko įrašo įveda tos paskyros el. paštą ir išsaugo. Tai suteikia tvirtinimo teisę vadybininko parkui. Norėdami atsieti paskyrą, išvalykite lauką ir išsaugokite.

Anksčiau įvestos asmeninės išlaidos laukia patvirtinimo. Išlaidas galima patvirtinti ir užbaigus reisą. Pirkimų PDF nurodoma asmeninės išlaidos būsena bei ją patvirtinęs asmuo.

## Uždarymo datos filtras ir administratoriaus tvirtinimas

Per **SQL Editor** paleiskite [uždarymo datų ir administratoriaus tvirtinimo migraciją](supabase/migrations/20261124000200_journey_report_dates_admin_approval.sql), tada paskelbkite programos failus. PDF sąraše pasirinkus **Užbaigti**, filtrai **Uždaryta nuo** ir **Uždaryta iki** apima visas pasirinktas dienas Lietuvos laiku. Administratorius gali tvirtinti kitų vairuotojų asmenines išlaidas abiejuose parkuose per **Kelionės lapas → Asmeninių išlaidų tvirtinimas**.

## Nuotraukos ataskaitose

Per **SQL Editor** paleiskite [ataskaitų su nuotraukomis migraciją](supabase/migrations/20261124000300_atomic_photo_reports.sql), tada paskelbkite programos failus. Defektų, vilkiko priėmimo ir krovimo schemų formos prieš pateikimą automatiškai sumažina pasirinktas nuotraukas. Jei failo apdoroti ar įkelti nepavyksta, formos duomenys lieka užpildyti.

## Reisų patikra ir baudų tvirtinimas

Per **SQL Editor** paleiskite [reisų patikros ir baudų migraciją](supabase/migrations/20261124000400_journey_review_and_fines.sql). Reikia jau įdiegtų asmeninių išlaidų tvirtinimo ir administratoriaus tvirtinimo migracijų. Atnaujinkite funkciją [`journey-fleethand`](supabase/functions/journey-fleethand/index.ts) ir paskelbkite programos failus, įskaitant `locales`.

Instruktoriai ir susieti vadybininkai gali pasirinkti savo parko reisą ir peržiūrėti apskaičiuotus rodmenis. **Išlaidų ir baudų tvirtinimas** leidžia išsaugoti sprendimą dėl asmeninių išlaidų ir baudų, įskaitant apmokėtas įmonės kortele.

## Kelionės lapo tvirtinimo laiškai

Įvesdamas grynaisiais apmokėtą išlaidą, vairuotojas pasirenka savo parko vadybininką. Pranešimas siunčiamas į **Nustatymai → Vadybininkų valdymas** nurodytą pranešimų adresą arba į susietos paskyros el. paštą, jei atskiro adreso nėra. Vadybininkui tvirtinti programoje reikia susietos paskyros. Baudos ir reiso pradžios datos išimtys siunčiamos instruktoriui, kurį administratorius priskiria skiltyje **Kelionės lapo instruktorių priskyrimas**.

Diegimui pritaikykite [laiškų eilės migraciją](supabase/migrations/20261130001000_journey_approval_email.sql) ir [vadybininko pasirinkimo migraciją](supabase/migrations/20261130001100_journey_cash_manager.sql). Įdiekite `journey-approval-mail` su `--no-verify-jwt`. Sugeneruokite vieną atsitiktinį raktą ir įrašykite jį į funkcijos `JOURNEY_APPROVAL_JOB_SECRET` bei „Supabase Vault“ `gby_journey_approval_job_secret`. Funkcija naudoja esamus `SMTP_*` nustatymus. Paleiskite [„Cron“ užduoties SQL](supabase/functions/journey-approval-mail/schedule.sql) tame pačiame projekte.
