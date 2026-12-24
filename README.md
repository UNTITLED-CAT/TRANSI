# TRANSI

Навигатор общественного транспорта для Android. Расписание, карта и поиск маршрута лежат на телефоне и
работают без интернета, из сети приходят только опоздания, платформы и новые данные.

| Папка | Что в ней |
| --- | --- |
| [`transi_app/`](transi_app/) | Приложение на Flutter |
| [`transit_core/`](transit_core/) | Логика без экранов: расписание, поиск, табло, слежение, и сборка данных регионов |
| [`.github/workflows/data.yml`](.github/workflows/data.yml) | Дважды в неделю собирает файлы всех регионов и кладёт их в выпуск [`data`](../../releases/tag/data) |

Как собрать приложение и данные, написано в README внутри папок. Новый регион: одна строка в
[`transit_core/server/regions.json`](transit_core/server/regions.json).

## Лицензия и источники

Код: [GPL-3.0](LICENSE).

- Расписание: DELFI e.V. через [gtfs.de](https://gtfs.de), CC BY 4.0.
- Опоздания: gtfs.de и [Transitous](https://transitous.org). Маршруты и табло вне региона, платформы и номера
  поездов: Transitous.
- Карта и линии пути: © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors,
  [Overture Maps Foundation](https://overturemaps.org), ODbL.
