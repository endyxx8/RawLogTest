# RawLogTest

Testovací iPhone aplikace. Zjistí, kolik RAW snímků za sekundu telefon zvládne, a natočí krátký klip v Apple Log 2 nebo Apple Log.

Potřebuje iOS 17.2 nebo novější. Značku Apple Log 2 umí do souboru zapsat až iOS 26.

## Jak to funguje

1. Za každý snímek náhledu si aplikace vyžádá jeden 14bit RAW přes rozhraní pro focení.
2. GPU ho vyvolá: odečte černou, vyváží bílou, dopočítá barvy, opraví přepaly a převede do gamutu Apple Log 2.
3. Použije křivku Apple Log a uloží 10bit HEVC nebo ProRes se zvukem.

Aplikace nepoužívá odšumění, doostření ani tone mapping.

## Sestavení bez Macu

1. Nahraj tuhle složku do repozitáře na GitHubu.
2. Na kartě **Actions** počkej na dokončení úlohy **Sestavit IPA**.
3. Stáhni výsledek `RawLogTest` a rozbal ho. Uvnitř je `RawLogTest.ipa`.

Na Macu stačí `brew install xcodegen`, `xcodegen generate` a otevřít projekt v Xcode.

## Instalace z Windows

1. Nainstaluj Sideloadly a připoj iPhone kabelem.
2. Přetáhni do něj `RawLogTest.ipa` a přihlas se svým Apple ID.
3. V iPhonu zapni **Nastavení > Soukromí a zabezpečení > Režim pro vývojáře**.
4. V **Nastavení > Obecné > VPN a správa zařízení** potvrď důvěru svému Apple ID.

S bezplatným Apple ID aplikace po 7 dnech přestane fungovat a je potřeba ji nainstalovat znovu.

## Test

1. Přepni telefon do tichého režimu, jinak může při každém snímku cvaknout závěrka.
2. Vypni zámek otáčení, aby aplikace poznala polohu telefonu.
3. Namiř na dobře osvětlenou scénu a stiskni **1. Změřit RAW**. Trvá to asi 20 sekund.
4. Nech Apple Log 2, 4K, HEVC, 24 fps a 5 s a stiskni **2. Natočit klip**.
5. Přes tlačítka **Klip** a **Report** pošli oba soubory do počítače. Jsou i v aplikaci Soubory.

Expozice, bílá a ostření se při natáčení zamknou. Náhled ukazuje běžný obraz z kamery, ne log.

## Jak číst výsledek

| RAW/s | Co to znamená |
|---|---|
| 29 a víc | Stačí na 30 fps |
| 24 až 29 | Stačí na 24 fps, případně 25 |
| pod 24 | Video by trhalo, chybějící snímky se jen opakují |

Když **Převod nestíhal** nebo **Enkodér nestíhal** není 0, zkus Full HD nebo kratší klip.

V části o klipu zkontroluj řádek **Log křivka**. Když je tam `neuvedeno`, nastav v DaVinci Resolve barevný prostor klipu ručně na Apple Log 2.

## Co tahle verze neumí

- Neopravuje tmavší a barevně posunuté okraje objektivu.
- Nemá stabilizaci, ruční závěrku ani ISO a používá jen hlavní kameru.
- Barvy vycházejí z metadat telefonu a ještě se musí doladit podle skutečného klipu.
