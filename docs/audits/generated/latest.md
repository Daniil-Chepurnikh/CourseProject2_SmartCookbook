# SmartCookbook — машинный технический отчёт

> Файл формируется автоматически скриптом `scripts/audit.sh` и
> перезаписывается при каждом аудите. Правки вручную теряются:
> экспертные выводы нужно оформлять в `docs/audits/reports/`.

| Параметр | Значение |
| --- | --- |
| Ревизия | `ba6641b94ef92c4a72e58460bcb5d64b2b6d793a` |
| Ветка | `docs/audit-system` |

## Результаты проверок

| Area | Check | Status | Detail |
| --- | --- | --- | --- |
| Backend | .NET SDK | Passed | dotnet CLI available |
| Backend | Solution | Passed | CourseProject2_SmartCookbook.slnx |
| Backend | restore | Passed | log: Backend-restore.log |
| Backend | build (Release) | Passed | log: Backend-build-Release.log |
| Backend | format | Passed | log: Backend-format.log |
| Backend | Tests | Not Configured | no test project found (Microsoft.NET.Test.Sdk or <IsTestProject>true) |
| Frontend | Project detection | Not Configured | no package.json found outside generated directories; frontend checks are not applicable yet |
| Backend | NuGet vulnerabilities | Passed | no vulnerable packages found, log: nuget-vulnerabilities-CourseProject2-SmartCookbook-slnx.log |
| Frontend | dependency audit | Not Configured | no package.json found |

## Пропущенные и непроверенные проверки

Проверки, не приведшие к подтверждённому результату. Они не считаются
успешно пройденными.

| Область | Проверка | Состояние | Причина |
| --- | --- | --- | --- |
| Backend | Tests | Not Configured | no test project found (Microsoft.NET.Test.Sdk or <IsTestProject>true) |
| Frontend | Project detection | Not Configured | no package.json found outside generated directories; frontend checks are not applicable yet |
| Frontend | dependency audit | Not Configured | no package.json found |

## Ограничения аудита

- Автоматические проверки покрывают только то, что реально настроено
  в репозитории: сборку, форматирование, тесты и анализ уязвимостей.
- Архитектура, качество кода, безопасность браузерного кода, контракты
  API и доступность интерфейса автоматикой не оцениваются; для этого
  нужен экспертный аудит по `docs/audits/METHODOLOGY.md`.
- Направления, помеченные `Not Configured` или `Not Implemented`,
  означают отсутствие соответствующей части приложения, а не её
  исправность.
- Ссылки вида `log: <имя>` указывают на файлы в каталоге артефактов
  запуска workflow или в локальном каталоге `.audit/logs/`; в
  репозиторий логи не попадают.

## Постоянные ссылки на проверки

- [CI](../../../.github/workflows/ci.yml)
- [CodeQL](../../../.github/workflows/codeql.yml)
- [Dependency Review](../../../.github/workflows/dependency-review.yml)
- [Аудиторский workflow](../../../.github/workflows/audit-report.yml)
