# Stan Claude'a na Touch Barze

Mała apka na macOS, która pokazuje na Touch Barze MacBooka, co w tej chwili robi Claude Code: myśli, wykonuje polecenie, czeka na Ciebie albo skończył. Gdy pracuje kilka konwersacji naraz, jedno stuknięcie pokazuje je z tytułami i stanami, a stuknięcie w którąś przełącza na nią aplikację Claude.

English version: [README.md](README.md)

![Stany małego przycisku (po lewej) i przyciski konwersacji (po prawej)](docs/preview.pl.png)

Projekt nieoficjalny. Nie jest powiązany z Anthropic ani Apple i nie ma ich poparcia.

## Co dostajesz

- **Jeden przycisk przy regulacji jasności.** Iskra animowana według najpilniejszego stanu ze wszystkich sesji, z jednym słowem podpisu.
- **Pomarańczowe tło**, gdy któraś konwersacja czeka na Twoją zgodę albo odpowiedź.
- **`×N` i zielona kropka**, gdy aktywnych jest kilka konwersacji i któraś już skończyła.
- **Stuknięcie przy dwóch lub więcej aktywnych konwersacjach:** w części paska należącej do aplikacji pojawiają się duże przyciski, po jednym na konwersację, z tytułem i stanem. Stuknięcie w któryś otwiera tę konwersację w aplikacji Claude. Przyciski zostają, żeby dało się skakać między konwersacjami; chowa je ponowne stuknięcie małego przycisku, krzyżyk albo 30 sekund bez dotykania.
- **Stuknięcie przy jednej aktywnej konwersacji:** otwiera ją od razu.
- Skończona konwersacja zachowuje znaczek „gotowe”, dopóki do niej nie zajrzysz (najdłużej 15 minut).

Podpisy są po polsku na Macu z polskim językiem systemu, a na pozostałych po angielsku.

## Wymagania

- MacBook Pro z Touch Barem.
- Xcode Command Line Tools (`xcode-select --install`). Pełny Xcode nie jest potrzebny.
- Claude Code z obsługą hooków. Przełączanie konwersacji wymaga aplikacji Claude na Maca; sesje uruchomione w terminalu też pokazują stan.

Sprawdzone na MacBooku Pro 16" 2019 (Intel) z macOS 26.5.

## Instalacja

```bash
git clone https://github.com/berni73/touchbar-claude-status.git
cd touchbar-claude-status
./install.sh
```

Instalator robi trzy rzeczy:

1. Buduje `ClaudeTouchBar.app` w tym folderze.
2. Dodaje element logowania (`~/Library/LaunchAgents/local.claude-touchbar.plist`), żeby apka startowała razem z sesją i wracała po awarii.
3. Dopisuje hooki do `~/.claude/settings.json`. Poprzedni plik zostaje obok jako `settings.json.bak-touchbar`; pozostałe ustawienia i hooki są zachowane.

Nie przenoś folderu po instalacji: element logowania i hooki wskazują na pliki w środku. Po przeniesieniu albo po pobraniu aktualizacji uruchom `./install.sh` jeszcze raz.

Jeśli Claude Code zgłasza nieznane zdarzenia hooków (starsze wersje), zainstaluj mniejszy zestaw:

```bash
BASIC_HOOKS=1 ./install.sh
```

Usunięcie wszystkiego:

```bash
./uninstall.sh
```

## Jak to działa

```
hooki Claude Code ──> hook.sh ──> ~/.claude/touchbar/sessions/<session_id>
                                              │
                 ClaudeTouchBar.app sprawdza te pliki (2,5 raza na sekundę)
                                              │
                  mały przycisk w Control Stripie + duże przyciski na żądanie
```

- **Hooki.** Każdy hook woła `hook.sh <stan>`, który zapisuje jeden mały plik na sesję: w pierwszym wierszu stan, w drugim ścieżkę zapisu sesji.

  | Zdarzenie | Stan |
  |---|---|
  | `UserPromptSubmit`, `PostToolUse`, `PostToolUseFailure`, `PermissionDenied` | myślę |
  | `PreToolUse` | pracuję (czekam, jeśli narzędzie to pytanie do Ciebie albo plan do akceptacji) |
  | `PermissionRequest` | czekam |
  | `Stop` | gotowe |
  | `StopFailure`, `Interrupt`, `SessionEnd` | sesja znika |

- **Mały przycisk.** Wstawiany do Control Stripa przez prywatne API `DFRFoundation` (tak samo jak w MTMR i Pock). Control Strip przyjmuje jeden dodatkowy przycisk o stałej szerokości (ok. 55 pt), dlatego wszystko mieści się w jednym.
- **Duże przyciski.** Pokazuje je drugi proces (`ClaudeTouchBar --overlay`, uruchamiany przez główny) jako systemową nakładkę na Touch Bar.
- **Przełączanie konwersacji.** Apka łączy `session_id` z hooka z konwersacją w aplikacji, czytając `~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json` (pola `cliSessionId`, `sessionId`, `title`, `lastFocusedAt`), i otwiera `claude://code/continue?session=local_<id>`.
- **Przerwane tury.** Jeśli hook `Interrupt` nie odpali, apka zauważa wpis `[Request interrupted by user]` na końcu zapisu sesji i czyści stan.

Wszystko zostaje na Twoim Macu. Apka czyta lokalne pliki i niczego nigdzie nie wysyła.

## Ograniczenia, o których warto wiedzieć

- **Prywatne i nieudokumentowane interfejsy.** API Touch Bara jest prywatne dla Apple, a odnośnik i magazyn sesji to wnętrzności aplikacji Claude. Każde z nich może się zmienić po aktualizacji i zepsuć apkę.
- **Brak osobnego stanu „piszę”.** Claude Code nie daje wiarygodnego sygnału na żywo, kiedy kończy się myślenie, a zaczyna odpowiedź, więc oba stany widać jako „myślę”. Zapis sesji jest uzupełniany dopiero po całej wiadomości, a hook `MessageDisplay` odpala tylko przy niektórych krótkich wiadomościach i po fakcie.
- **Hooki są globalne.** Działają w każdej sesji Claude Code na tym Macu. Każde wywołanie trwa około 35 ms.
- **Duże przyciski zasłaniają własne przyciski aplikacji na Touch Barze** (na przykład podpowiedzi słów), dopóki są pokazane.
- **Bez notaryzacji.** Apka jest budowana i podpisywana lokalnie, więc działa na Macu, który ją zbudował.

## Testowanie bez dotykania paska

| Co | Jak |
|---|---|
| Bieżący stan | `cat ~/.claude/touchbar/current` (pierwszy wiersz: stany; dalej po wierszu na aktywną konwersację) |
| Symulowane stuknięcie małego przycisku | `echo 1 > ~/.claude/touchbar/tap` |
| Symulowany wybór konwersacji | `echo sid:<początek id sesji> > ~/.claude/touchbar/tap` |
| Co zrobiły stuknięcia | `tail ~/.claude/touchbar/tap.log` |
| Narysowanie przykładowych wyglądów do pliku | `ClaudeTouchBar.app/Contents/MacOS/ClaudeTouchBar --render out.png pl` |
| Osobny zestaw plików stanu | `CLAUDE_TOUCHBAR_DIR=/jakis/katalog` |
| Restart po przebudowie | `launchctl kickstart -k gui/$(id -u)/local.claude-touchbar` |

`screencapture -b plik.png` robi zdjęcie Touch Bara, ale wychodzi ono czarne, gdy pasek sam zgasł po około minucie bez klawiatury. Zanim wyciągniesz wnioski z czarnego zrzutu, sprawdź czas bezczynności.

## Gdy coś nie działa

- **Nie ma iskry na pasku.** Uruchom polecenie restartu z tabeli, potem sprawdź `launchctl print gui/$(id -u)/local.claude-touchbar | grep state`.
- **Iskra nigdy się nie animuje.** Hooki nie odpalają. Sprawdź, czy w `~/.claude/settings.json` są wpisy z `hook.sh` i czy w `~/.claude/touchbar/sessions/` pojawiają się pliki, gdy Claude pracuje.
- **Stuknięcie otwiera aplikację Claude, ale nie konwersację.** Sesji nie ma w magazynie aplikacji (sesja z terminala) albo aplikacja zmieniła format odnośnika.

## Zbuduj to sam z Claude'em

W [PROMPT.pl.md](PROMPT.pl.md) są dwa prompty dla Claude Code: jeden instaluje to repozytorium na Twoim Macu i sprawdza, czy działa, a drugi opisuje całe rozwiązanie, żeby Claude mógł je zbudować od zera albo przerobić.

Komentarze w kodzie i wpisy w logu są po polsku.

## Licencja

MIT, patrz [LICENSE](LICENSE).
