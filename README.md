# transmission-desktop-widget

Mały widget na pulpit macOS: pokazuje torrenty z [Transmission](https://transmissionbt.com) w sieci domowej, ich postęp w % i pozostały czas.

*[English below](#english)*

<img src="docs/widget.png" width="380" alt="Widget z listą torrentów, paskami postępu i pozostałym czasem">

## Działanie

- Odświeża się co 5 sekund. Najpierw pokazuje pobierane torrenty, tyle, ile mieści się w widgecie.
- Łączy się tylko w domu. Przed każdym zapytaniem porównuje adres MAC routera z zapamiętanym. Odczytuje go z ustawień systemu, więc w obcej sieci niczego nie wysyła.
- Tło to systemowe Liquid Glass (macOS 26 i nowsze), zgodne z ustawieniem przezroczystości.
- Login i hasło trzyma w Pęku kluczy. Po odrzuceniu hasła nie ponawia prób, żeby Transmission nie zablokowało dostępu.

## Instalacja

Potrzebny jest macOS 14 lub nowszy i narzędzia deweloperskie Apple w wersji 26 lub nowszej (`xcode-select --install`).

```bash
git clone https://github.com/JerzyD72/transmission-desktop-widget.git
cd transmission-desktop-widget
./build.sh
open ~/Applications/TransmissionWidget.app
```

Przy pierwszym uruchomieniu, **będąc w domu**, podaj adres Transmission, np. `192.168.1.10:9091`. Bieżąca sieć zostanie zapamiętana jako domowa. Jeśli macOS zapyta o dostęp do sieci lokalnej, zezwól.

Widget można przeciągać, a ciągnąc za prawy dolny róg, zmieniać jego rozmiar. Pod prawym przyciskiem myszy są: otwieranie strony Transmission, zmiana adresu i sieci (np. po wymianie routera), uruchamianie przy logowaniu i zakończenie.

## Ograniczenia

- Przy adresie `http://` hasło idzie przez sieć lokalną bez szyfrowania, tak samo jak na stronie Transmission.
- Dla `http://` podaj adres IP albo nazwę `.local`; inne nazwy macOS może zablokować.
- Pamiętana jest jedna sieć domowa.

## Testowanie bez Transmission

```bash
/usr/bin/python3 test/mock.py 9599 test:test
```

Potem w widgecie podaj adres `127.0.0.1:9599` oraz login i hasło `test`.

## English

A small macOS desktop widget that lists torrents from Transmission on your home network, with progress and time left. The interface is in Polish.

- Refreshes every 5 seconds and shows as many torrents as fit, active downloads first.
- Drag it anywhere on the desktop; drag the bottom-right corner to resize.
- Connects only at home: before each request it compares the router's MAC address, read from the system's network settings, with the saved one. On any other network it sends nothing.
- Uses the system Liquid Glass background (macOS 26 and later).
- Keeps your login in the Keychain.

Requires macOS 14+ and Apple's command line tools 26 or later (`xcode-select --install`). Run `./build.sh`, then open `~/Applications/TransmissionWidget.app`. **While at home**, enter your Transmission address (e.g. `192.168.1.10:9091`) and click "Zapisz" (Save); the current network is remembered as home. Right-click the widget for options.

## Licencja / License

[MIT](LICENSE)
