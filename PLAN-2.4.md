# RawLog 2.4, pracovní plán

Vychází z verze 2.3. Pořadí je podle přínosu pro natáčení, uvnitř oddílu jde nejdřív to horní.

## Co ukázalo měření vzhledů 2.3

Porovnání 24 barevných vzhledů s 50 záběry z každého filmu (`rozdil.py` v pracovní složce), náš obraz je klip z pokoje:

- Zabarvení stínů, středu a světel sedí většinou do 1–3 jednotek.
- Stíny jsou světlejší: čtvrtina nejtmavších bodů končí u filmů kolem L 6, u nás kolem L 17.
- Sytost je nižší: zhruba polovina u červené, pleti a modré, 0,7 u žluté a zelené. Část rozdílu dělá šedý pokoj.
- Dnešní výpočet má jednu sytost pro teplé a jednu pro studené barvy. Filmy ale mění každou barvu jinak.

## 1. Vzhledy blíž předloze

- [x] Vlastní křivka jasu pro každý film: hlubší stíny, pozvolná světla
- [x] Odstín, sytost a jas zvlášť pro šest barev, s ochranou pleti
- [x] Filmová sytost: sytější barva zároveň tmavne
- [x] Varianty podle scény u filmů, které mají víc tváří (den, noc, interiér)
- [x] Zkušební sada záběrů s lidmi, venku a v noci, ne jen pokoj
- [x] Nové filmy, změřené stejně
- [ ] LUT z vlastní předlohy: obrázek z filmu -> vzhled -> .cube

## 2. Vzhledy při natáčení a v galerii

- [x] Filmový vzhled na živém náhledu, záznam zůstane v logu (dnes umí jen vlastní LUT)
- [x] Zapamatovat vzhled ke klipu a otevřít ho s ním v galerii
- [x] Síla vzhledu, oblíbené, porovnání před a po
- [ ] Expozice, teplota a kontrast pod vzhledem, i do .cube

## 3. Pomoc na place

- [x] Scéna, záběr, pokus: název souboru, klapka, hvězdička, poznámka, seznam pro DaVinci
- [x] Průsvitný poslední záběr přes obraz kvůli návaznosti
- [x] Waveform, RGB parade a vektorskop s čárou pleti
- [x] Šedá karta: jedním klepnutím bílá i expozice
- [ ] Nahrávání pár sekund před stiskem
- [x] Data gyroskopu ke klipu pro stabilizaci na počítači
- [x] Anamorfický náhled (nasazený anamorfot)
- [x] Víc míst ostření než A a B

## 4. Kvalita a spolehlivost

- [ ] Doladit texturu a plynulost podle skutečného klipu z 2.3
- [x] Rohy a barevný posun pro ostatní objektivy (kalibrace podle bílé zdi)
- [ ] Opakované snímky v jasných záběrech
- [x] Výběr mikrofonu a hlasitost nahrávání (ukazatel hlasitosti, místa a tepla už je)

## Co nejde slíbit

Přesná kopie filmu z LUT. Světlo, kostýmy a kulisy v záběru barva nenahradí.
