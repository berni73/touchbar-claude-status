# Prompty dla Claude Code

Dwa prompty do wklejenia w Claude Code na MacBooku Pro z Touch Barem. Pierwszy instaluje to repozytorium. Drugi opisuje całe rozwiązanie, żeby Claude mógł je zbudować od zera albo przerobić po Twojemu.

English version: [PROMPT.md](PROMPT.md)

## 1. Zainstaluj to repozytorium i sprawdź, czy działa

```text
Chcę mieć na tym Macu wskaźnik stanu Claude'a na Touch Barze z repozytorium
https://github.com/berni73/touchbar-claude-status.

To mała apka, która wstawia na Touch Bar MacBooka jeden przycisk pokazujący, co robi
Claude Code (myśli, pracuje, czeka na mnie, skończył). Stan poznaje z hooków w
~/.claude/settings.json, a startuje przy logowaniu przez LaunchAgenta.

Zrób to w tej kolejności:

1. Sprawdź, czy ten Mac ma Touch Bar (działa proces TouchBarServer) i czy jest clang.
   Jeśli czegoś brakuje, zatrzymaj się i powiedz mi o tym.
2. Sklonuj repozytorium do ~/touchbar-claude-status. Zanim cokolwiek uruchomisz,
   przeczytaj install.sh, hook.sh i tools/settings_hooks.py i napisz mi w kilku linijkach,
   co zmienią na moim komputerze: LaunchAgent i hooki dopisane do pliku ustawień.
   Poczekaj na moje OK.
3. Uruchom ./install.sh. Jeśli Claude Code zgłosi potem nieznane zdarzenia hooków,
   uruchom go jeszcze raz z BASIC_HOOKS=1.
4. Sprawdź to sam, zamiast prosić mnie, żebym patrzył:
   - agent działa: launchctl print gui/$(id -u)/local.claude-touchbar
   - gdy wykonujesz polecenie, w ~/.claude/touchbar/current jest „pracuję” (albo „working”)
   - pozostałe ustawienia i hooki w ~/.claude/settings.json są nietknięte (kopia jest
     w settings.json.bak-touchbar)
   - zrób zdjęcie paska przez `screencapture -b`. Jeśli wyjdzie czarne, to pasek sam zgasł,
     bo od minuty nie dotykałem klawiatury. To nie jest błąd; napisz to, zamiast zgadywać.
5. Napisz, co sprawdziłeś, a czego nie mogłeś (nie stukniesz fizycznie w pasek, więc
   poproś mnie o jedno stuknięcie w przycisk i odczytaj potem ~/.claude/touchbar/tap.log).

Nie zmieniaj kodu apki, dopóki coś nie zawiedzie, i nie usuwaj z mojego pliku ustawień
niczego, czego nie dodał instalator.
```

## 2. Zbuduj to od zera

```text
Chcę małą natywną apkę na macOS, która pokazuje na Touch Barze mojego MacBooka Pro, co
robi Claude Code, żebym jednym spojrzeniem widział, czy myśli, pracuje, czeka na mnie,
czy skończył — także wtedy, gdy jestem w innej aplikacji. Gdy pracuje kilka konwersacji
naraz, chcę widzieć wszystkie i przełączać się na wybraną stuknięciem.

Zachowanie, o które mi chodzi:
- Jeden przycisk przy regulacji jasności: ikona iskry animowana według najpilniejszego
  stanu ze wszystkich sesji, z jednym słowem podpisu (myślę / pracuję / czekam / gotowe).
  Pomarańczowe tło, gdy któraś sesja na mnie czeka. Przy kilku aktywnych sesjach mały
  licznik „×N” i zielona kropka, gdy któraś już skończyła.
- Stuknięcie przy dwóch lub więcej aktywnych sesjach pokazuje w części paska należącej do
  aplikacji duże przyciski, po jednym na sesję, z tytułem konwersacji i jej stanem.
  Stuknięcie w któryś otwiera tę konwersację w aplikacji Claude. Duże przyciski po tym
  ZOSTAJĄ, żebym mógł skakać między konwersacjami; chowa je ponowne stuknięcie małego
  przycisku, krzyżyk albo 30 sekund bez dotykania.
- Przy dokładnie jednej aktywnej sesji stuknięcie od razu otwiera tę konwersację.
- Skończona sesja zachowuje znaczek „gotowe”, dopóki nie zajrzę do tej konwersacji,
  najdłużej 15 minut.
- Apka startuje przy logowaniu i sama wraca po awarii.

Co już wiem, żebyś nie musiał odkrywać tego na nowo:

Stan pochodzi z hooków Claude Code w ~/.claude/settings.json. Każdy hook woła malutki
skrypt powłoki ze stanem jako argumentem; skrypt czyta JSON hooka ze standardowego wejścia
i zapisuje jeden plik na sesję w ~/.claude/touchbar/sessions/<session_id> (wiersz 1: stan,
wiersz 2: transcript_path). Mapowanie: UserPromptSubmit, PostToolUse, PostToolUseFailure
i PermissionDenied to myślenie; PreToolUse to praca, poza AskUserQuestion i ExitPlanMode,
które oznaczają czekanie; PermissionRequest to czekanie; Stop to koniec; StopFailure,
Interrupt i SessionEnd usuwają plik. Apka sprawdza ten folder kilka razy na sekundę. Hooki
dopisz do istniejącego pliku ustawień, nigdy go nie zastępuj, i zostaw kopię.

Strona Touch Bara korzysta z prywatnego API Apple DFRFoundation, tak jak MTMR i Pock:
+[NSTouchBarItem addSystemTrayItem:] razem z DFRElementSetControlStripPresenceForIdentifier
wstawiają własny element do Control Stripa, a
+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:] pokazuje pasek nad
częścią aplikacji. Symbole ładuj przez dlopen/dlsym, żeby nie linkować niczego prywatnego.
Wystarczy jeden plik Objective-C kompilowany clangiem z Command Line Tools; Xcode nie jest
potrzebny. Podpisz ją ad hoc i uruchamiaj jako aplikację pomocniczą (LSUIElement).

Fakty zmierzone na MacBooku Pro 16" z 2019 roku z macOS 26:
- Control Strip pokazuje tylko JEDEN dodatkowy element naraz (drugi addSystemTrayItem
  zastępuje pierwszy) i ma stałą szerokość ok. 55 pt; szerszy widok jest ucinany. Dlatego
  przyciski poszczególnych sesji muszą być w pasku systemowo-modalnym.
- Działający układ to dwa procesy: główny trzyma element w Control Stripie i uruchamia
  pomocniczy, który pokazuje pasek modalny (identyfikator nil). Pomocniczy startuj parę
  sekund po zarejestrowaniu elementu, a przed ponownym pokazaniem najpierw chowaj.
  Procesy porozumiewają się małymi plikami w ~/.claude/touchbar.
- Control Strip potrafi zgubić element po uśpieniu, więc potwierdzaj jego obecność po
  wybudzeniu i mniej więcej co 30 sekund.
- Konwersację w aplikacji Claude otwiera claude://code/continue?session=local_<id>.
  session_id z hooka łączy się z tym id przez pliki
  ~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json (pola
  cliSessionId, sessionId, title, lastFocusedAt w milisekundach, zapisywane z kilku-
  sekundowym opóźnieniem). To nieudokumentowane wnętrzności; licz się z tym, że się zmienią.
- Myślenia i pisania nie da się odróżnić na żywo. Zapis sesji .jsonl jest uzupełniany
  dopiero po całej wiadomości, a hook MessageDisplay odpala tylko przy niektórych krótkich
  wiadomościach i po fakcie. Nie trać czasu na stan „piszę”.
- Gdy użytkownik przerwie turę i żaden hook nie odpali, ostatni wpis użytkownika w zapisie
  sesji zaczyna się od „[Request interrupted by user”. Użyj tego awaryjnie i ufaj tylko
  wpisowi nowszemu niż plik stanu.

Jak sprawdzać, skoro nie dotkniesz paska:
- `screencapture -b out.png` robi zdjęcie Touch Bara. Jest CZARNE, gdy pasek sam zgasł po
  około minucie bez klawiatury (sprawdź HIDIdleTime przez `ioreg -c IOHIDSystem`). Nigdy
  nie wnioskuj z czarnego zrzutu, że apka coś ukryła. Przed oglądaniem przytnij zrzut do
  prawej części, bo w środku widać podpowiedzi słów z tego, co akurat piszę.
- Daj apce stuknięcie testowe z pliku (na przykład zapis do ~/.claude/touchbar/tap działa
  jak dotknięcie) i log stuknięć, tryb `--render plik.png`, który rysuje obrazy przycisków
  do pliku, oraz plik z bieżącym stanem. Wtedy każdą ścieżkę przetestujesz sam.
- Skrypt hooka przetestuj, podając mu przykładowy JSON, zanim wepniesz go w ustawienia.

Zanim zaczniesz, zapytaj mnie o wszystko, co jest kwestią gustu (podpisy i język, czy duże
przyciski mają pojawiać się same, czy dopiero po stuknięciu), oraz przed zmianą
~/.claude/settings.json i dodaniem elementu logowania. Na koniec napisz wprost, co
przetestowałeś, a co mogę sprawdzić tylko ja, stukając w pasek.

Gotowa implementacja jest pod adresem https://github.com/berni73/touchbar-claude-status,
jeśli chcesz porównać albo od niej zacząć.
```
