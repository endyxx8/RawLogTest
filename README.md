# RawLog

Filmařská kamera pro iPhone. Natáčí z RAW dat senzoru rovnou do Apple Log 2 nebo Apple Log, bez odšumění, doostření a tone mappingu od iOS.

Potřebuje iOS 17.2 nebo novější. Značku Apple Log 2 umí do souboru zapsat až iOS 26, na starším ji nastavíš ve střihovém programu ručně.

## Instalace z Windows

1. Připoj iPhone kabelem a v telefonu potvrď, že počítači důvěřuješ.
2. Přetáhni `RawLog.ipa` do Sideloadly, zadej Apple ID a stiskni **Start**.
3. V iPhonu potvrď důvěru v **Nastavení > Obecné > VPN a správa zařízení**.
4. Zapni **Nastavení > Soukromí a zabezpečení > Režim pro vývojáře**. Telefon se restartuje.

Novou verzi nainstaluj přes starou, nastavení i klipy zůstanou.

S bezplatným Apple ID je potřeba aplikaci po 7 dnech nainstalovat znovu. Starou předtím nemaž, smazaly by se i klipy v ní.

## První spuštění

Přepni telefon do tichého režimu, jinak může při snímání cvakat závěrka. Aplikace při prvním spuštění asi 15 sekund měří, jak rychle telefon umí posílat RAW snímky. Namiř ho přitom na osvětlenou scénu.

Když telefon nestačí na nastavenou snímkovou frekvenci, objeví se v obraze oranžové varování. Chybějící snímky se v klipu opakují a jejich počet je vidět při záznamu.

## Ovládání

| Tlačítko | Co dělá |
|---|---|
| Závěrka | Auto nebo úhel 45° až 360° |
| ISO | Auto nebo ručně. S pevnou závěrkou a ISO na Auto se ISO dorovnává samo |
| Bílá | Auto, zámek, nebo teplota a odstín. **Šedá karta** nastaví bílou i ISO podle karty v rámečku uprostřed |
| Ostření | Průběžné, zámek, nebo ručně. Klepnutím do obrazu zaostříš na místo. Až pět značek A–E: klepnutím uložíš místo, dalším na něj plynule přeostříš i při záznamu. Podržením značku přejmenuješ, dáš jí vlastní délku a průběh (plynule, rovnoměrně, rychlý konec) nebo ji vyřadíš ze sekvence. Tlačítko sekvence přeostří na další značku, je i v obraze |
| Mřížka | Třetiny, zlatý řez, 4 × 4, úhlopříčky. Se zapnutým výřezem se přizpůsobí jemu |
| Výřez | 2.39:1, 2:1, 1.85:1, 16:9, 1:1, 4:5 a 9:16 s nastavitelným ztmavením okolí |
| Čistý režim | Schová všechno kromě obrazu, mřížky, výřezu a záznamu. Varování zůstanou vidět |
| Vodováha | Srovnaný horizont zezelená |
| Zebra | Šrafy na přepalu senzoru, nebo ½ či 1 EV před ním |
| Zvýraznění ostrosti | Zeleně obarví ostré hrany |
| Lupa | Třikrát zvětší střed náhledu |
| Náhled | Rec.709, Log, filmový vzhled, vlastní LUT, nebo běžný obraz kamery. Také false color nebo EV zóny s legendou |
| Bodové měření | Podrž prst na obraze: ukáže, o kolik EV je místo od střední šedé a kolik zbývá do přepalu |
| Graf v rohu | Histogram, waveform, RGB parade nebo vektorskop s čárou pleti. Klepnutím přepneš na další |
| Klapka | Scéna, záběr a pokus. Zapíšou se do názvu souboru a pokus se po každém klipu zvedne sám |
| Návaznost | Průsvitný poslední nebo první snímek minulého klipu přes obraz |

Klepnutím na formát nahoře (například „24 fps · Open Gate 4K“) otevřeš **předvolby**: Cinematic 2.39, YouTube 16:9, Reels 9:16 a tvoje vlastní. Předvolba nastaví formát, závěrku, ISO, bílou i pomůcky najednou.

Lištu s nastavením zavřeš křížkem, klepnutím do obrazu nebo spuštěním záznamu. Podržením prstu na mřížce, výřezu nebo zebře ji otevřeš znovu.

Mřížka, výřez, návaznost, vzhled ani LUT se do záznamu nezapisují, ten je vždycky v logu. Nahrávat jde i tlačítky hlasitosti.

Barvy ve false color: zelená je střední šedá, růžová světlá pleť, oranžová méně než ½ EV pod přepalem, červená přepal, modrá hluboké stíny, fialová ztracené stíny. EV zóny mají jednu barvu na každou clonu od −6 do +6 okolo střední šedé, šedá je přesně na ní, červená je přepal.

**Nasazený anamorfot** (Nastavení, pod formátem) je pro skutečný anamorfotický nástavec na objektivu: 1,33×, 1,5×, 1,55×, 1,6×, 1,8× nebo 2×. Náhled, výřez, mřížka i návaznost se narovnají, klip zůstane stažený jako ze senzoru a dostane značku poměru pixelu, podle které ho střižna narovná. S filmovou simulací anamorfotu nemá nic společného.

**Data gyroskopu** (Nastavení > Stabilizace) uloží ke každému klipu soubor .gcsv se stejným názvem pro stabilizaci v Gyroflow. Sdílí a maže se spolu s klipem.

## Klipy

Klipy se ukládají do galerie v aplikaci, kde je u každého vidět log, kodek a rozlišení přečtené ze souboru. Log je i v názvu souboru. Tlačítkem se šipkou uložíš klip do Fotek, nahoře jde uložit všechny. V aplikaci zůstanou, dokud je nesmažeš. V Nastavení jde zapnout ukládání rovnou do Fotek.

Klepnutím klip přehraješ v normálních barvách. Dole přepínáš vzhledy ve skupinách Základ (Rec.709, svoje LUT, Log), Moderní filmy, 80. a 90. léta, Klasika, Materiály a YouTube. Na dlaždicích vidíš náhled ze svého klipu, přejetím prstu po obrazu do strany přejdeš na další vzhled. Posuvníkem nastavíš sílu vzhledu, hvězdičkou ho dáš do oblíbených a tlačítkem s rozdělením ho porovnáš s obrazem bez vzhledu. Klip si vybraný vzhled pamatuje. Soubor se tím nemění, pořád je v logu.

Při exportu se vybraný vzhled zapeče jen do nové kopie. Filmový vzhled jde taky poslat jako soubor .cube a použít v DaVinci Resolve na původní log. Vzhledy filmů jsou vlastní: křivka světla, zabarvení stínů a světel i sytost sedmi barev jsou dopočítané ze zhruba 50 záběrů z každého filmu. Nejde o oficiální LUT.

Hvězdičkou v seznamu označíš dobrý záběr, přejetím doprava přidáš hodnocení a poznámku. **Seznam pro DaVinci** vyrobí tabulku se scénami, pokusy, poznámkami, vzhledy a údaji o kameře, v Resolve ji načteš přes File > Import Metadata To > Media Pool.

Když aplikace při natáčení spadne nebo dojde baterie, po dalším spuštění sama dokončí rozdělaný klip a dá ho do galerie. Chybět může nanejvýš pár posledních sekund.

**Exportovat video** vyrobí hotové video pro sdílení: vybereš vzhled, výřez (2.39:1, 16:9, 9:16 a další), jeho polohu a rozlišení. Aplikaci při exportu nech otevřenou. Export ulož do Fotek nebo sdílej, po zavření se z aplikace smaže. Původní klip zůstane.

## Projekty a seznam záběrů

V klapce je tlačítko **Záběry**. Otevře projekty: každý má seznam záběrů se scénou, číslem, popisem, velikostí (velký celek až velký detail), poznámkou k objektivu a pohybu a obrázkem ze storyboardu. Záběry píšeš jeden za druhým do horního pole, třeba „12A/3 celek, Petr vchází“ nebo jen popis. Celý seznam vložíš v nabídce **Vložit seznam záběrů**, jeden záběr na řádek, řádek „Scéna 5“ platí pro další řádky.

Klepnutím na záběr se nastaví klapka (projekt, scéna, záběr a další volný pokus) a zapne se. Nad tlačítky v obraze je pak vidět, co se točí a kolik je pokusů. Klepnutím na lištu se vrátíš do seznamu, šipkou přejdeš na další nehotový záběr. Obrázek ze storyboardu jde ukázat v rohu nebo průsvitně přes obraz, do záznamu se nezapisuje. Hvězdička u klipu označí záběr jako hotový.

## Údaje o kameře

Ke každému klipu se uloží ISO, závěrka (úhel i čas), bílá, objektiv, ohnisko přepočtené na 35 mm, snímková frekvence, rozměr, kodek, log, film, počet vynechaných snímků a časový kód začátku. Když se hodnota za záznamu měnila, třeba ISO v automatice, uloží se rozsah. V galerii je najdeš podržením prstu na klipu, **Údaje o kameře**. Jdou i do **Seznamu pro DaVinci** pod názvy polí z DaVinci Resolve. Tlačítko se stránkou vedle něj vyrobí **zprávu od kamery** jako PDF nebo text, seřazenou podle projektu, scény, záběru a pokusu.

Klip má stopu s časovým kódem podle denního času, bez vynechávání čísel. U 23,976 a 29,97 fps se počítá 24 a 30 čísel na vteřinu.

## Film

Tlačítko vlevo dole v obrazu přepíná Bez filmu, 8mm, 16mm, 35mm a 70mm. 8mm má nejhrubší zrno a nejměkčí kresbu, 70mm nejjemnější. Zrno vychází ze skutečného šumu senzoru, v každé barevné vrstvě se řídí jejím světlem a doplní se jen to, co do vzhledu filmu chybí. Nejvíc ho je ve stínech a středních tónech, ve světlech ubývá a zároveň rozrušuje nejjemnější kresbu. Silná světla mají načervenalou záři a černá se zvedá podle toho, kolik světla je v záběru.

Barvy zůstanou v logu. Profil se zapisuje přímo do záznamu a zpátky odstranit nejde, pro úplně čistý log vyber Bez filmu. Formát najdeš i v Nastavení > Obraz.

Na stejném místě je jemné odšumění a vyrovnání tmavých rohů. Objektiv 1× má vestavěné měření, každý objektiv jde zkalibrovat v **Kalibraci objektivu**: namíříš na bílou zeď a aplikace změří ztmavení i barevný posun rohů. Kalibrace platí pro objektiv, na kterém vznikla.

## Objektiv

Napodobí velký filmový objektiv: malou hloubku ostrosti a anamorfot. Klip se přitom natočí čistý a ostrý, všechno se dopočítá až v galerii a dá se kdykoli změnit nebo vypnout. Zrno a záře filmu přijdou až na hotový obraz po rozostření, takže leží stejně na ostrém i rozmazaném.

Zapneš ho tlačítkem **Objektiv** v kameře, nebo dodatečně u kteréhokoli klipu v přehrávači.

**Hloubka ostrosti** odhadne vzdálenost každého místa v obraze a rozostří ho podle vzorce skutečné čočky:

- Clona f/1,2 až f/8, velikost políčka Super 35, full frame nebo 65 mm.
- Rozostření jako od objektivu 35, 50, 85 nebo 135 mm, i když telefon točí na široko. **Podle záběru** nechá přesně to, co by na velké kameře udělalo ohnisko, kterým se točilo.
- Rozostřit jde všechno mimo rovinu ostrosti, jen pozadí, nebo jen popředí.
- Klepnutím do obrazu zaostříš. Obličej se pak sleduje. Podržením přidáš přeostření od daného místa v klipu.
- V podrobnostech je počet lamel clony, kočičí oko na krajích, okraj kotoučků, barevný lem, dýchání a ručně zadaná vzdálenost.

**Anamorfot** má tři charaktery (Čistý, Modrý, Vintage): vodorovné pruhy a odlesky od silných světel, oválné rozostření, prohnutí a měkčí kraje. Pruhy se počítají v každém snímku ze skutečných světel v obraze a jejich tvar vychází z měření záběrů ze skutečných anamorfotů: delší strana vede přes střed obrazu, barvu dá světlo i vrstva na skle a proti světlu leží druhý, měkčí odraz.

**Široký obraz** přepne při natáčení na nejširší objektiv, ořízne obraz na 2,39:1 a rozostří pozadí jako objektiv s dvojnásobným ohniskem, stejně jako skutečný anamorfot. Soubor klipu zůstane celý, formát jde v galerii vypnout. Záběr na výšku se neořezává.

**Pohyb** dopočítá neostrost pohybem jako závěrka 90°, 180° nebo 270° a k filmu přidá jemné chvění obrazu.

Při přehrávání je obraz přibližný, po zastavení se během chvíle dopočítá přesně. Export počítá každý snímek v plné kvalitě, je proto pomalý. Nejvíc práce mají jemné vlasy proti členitému pozadí a sklo, tam se může výřez splést.

Do DaVinci Resolve pošli export z galerie se vzhledem **Log**. Originál klipu je bez rozostření a bez zrna.

## Úsporný master

V Nastavení > Obraz. Zrno zabírá v souboru většinu místa, tenhle režim proto natočí čistý obraz a zrno dopočítá až galerie. S HEVC na 200 Mb/s je soubor asi pětkrát menší než ProRes HQ. Do DaVinci Resolve patří stejně jako u objektivu export z galerie.

## Barvy, střih a denní práce

V přehrávači jsou pod obrazem čtyři nástroje: **Vzhled**, **Barvy** (expozice, teplota, kontrast, barevná kolečka, vinětace), **Objektiv** a **Střih** (začátek a konec). Nastavení si klip pamatuje, soubor se nemění. Tlačítkem s obrázkem uložíš zobrazený snímek do Fotek.

Vzhled **Z obrázků** se vyrobí z fotek nebo snímků, které vybereš. Nejlíp funguje s 10 až 20 obrázky ze stejného filmu.

Export umí HEVC i ProRes 422 HQ a na přání vypálí název klipu a časový kód. **Denní práce** (nabídka nahoře v galerii) vyexportují víc klipů najednou.

## Zvuk

V Nastavení > Mikrofon vybereš vstup (vestavěný, USB, sluchátka, Bluetooth) a citlivost, pokud ji mikrofon dovolí měnit. Během záznamu se vstup nemění. Když zvuk narazí na strop, ukazatel zčervená.

## Co aplikace neumí

- Elektronickou stabilizaci přímo v telefonu. Data pro Gyroflow ano.
- Víc než 30 fps.
- Zapsat rozostření nebo anamorfot přímo při natáčení. Počítají se až v galerii, náhled před záznamem je jen přibližný.

## Sestavení

Každé nahrání na GitHub spustí úlohu **Sestavit IPA**. Artefakt `RawLog` obsahuje aplikaci, `Simulator` obrazovky a zkušební klipy ze simulátoru.
