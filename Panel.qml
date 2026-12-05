pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import qs.Ui as Ui
import "Model.js" as Model

// Hindsight status in the Omarchy bar: a brain icon that shows whether the
// server answers and how much work it has queued, and a panel with the
// server's numbers and one row per memory bank.
Ui.Panel {
  id: root
  moduleName: "io.github.devmarkpro.hindsight"
  ipcTarget: "io.github.devmarkpro.hindsight"

  // Injected by the bar when present (BarWidget's contract); Panel lacks it.
  property string fixedEdge: "center"
  // The bar facade (PluginBarApi for third-party widgets). Panel types `bar`
  // as QtObject; reading through var keeps the lookups untyped.
  readonly property var barApi: bar
  readonly property bool vertical: barApi ? barApi.vertical : false

  // ---- Settings (manifest barWidget.schema) --------------------------------
  readonly property string apiUrl: String(setting("apiUrl", "http://127.0.0.1:8888"))
  // The key comes from apiTokenFile when that is set, otherwise from apiToken.
  // A file keeps the key out of shell.json, which people often share.
  readonly property string apiTokenPath: Model.expandPath(setting("apiTokenFile", ""), Quickshell.env("HOME"))
  readonly property bool usesTokenFile: String(setting("apiTokenFile", "")).trim() !== ""
  readonly property string apiToken: usesTokenFile ? fileToken : Model.cleanToken(setting("apiToken", ""))
  // Set from the file's load signals rather than a text() binding, which
  // does not re-run when a load finishes after the binding first ran.
  property string fileToken: ""
  readonly property string dashboardUrl: Model.normalizeBaseUrl(setting("dashboardUrl", "http://127.0.0.1:9999"))
  readonly property int refreshIntervalSec: Math.max(10, Math.min(3600, Number(setting("refreshIntervalSec", 30)) || 30))
  readonly property bool pollInBackground: setting("pollInBackground", true) !== false
  readonly property bool showQueueCount: setting("showQueueCount", true) !== false
  readonly property bool checkForUpdates: setting("checkForUpdates", true) !== false

  // ---- Theme ----------------------------------------------------------------
  readonly property var font: Commons.Style.font
  readonly property color foreground: barApi ? barApi.foreground : Commons.Color.foreground
  readonly property color urgent: barApi ? barApi.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: barApi ? barApi.fontFamily : font.family
  readonly property color hoverFill: Commons.Style.hoverFillFor(foreground, Commons.Color.accent)
  readonly property color selectedFill: Commons.Style.selectedFillFor(foreground, Commons.Color.accent)
  // Chart marks: the theme's accent, and a lighter step of it for the second
  // series. Text never wears these; it stays in foreground and dim.
  readonly property color markColor: Commons.Color.accent
  readonly property color markColorLight: Commons.Util.alpha(Commons.Color.accent, 0.45)
  readonly property var locale: Qt.locale(String(Commons.I18n.formatLocale).replace("-", "_"))

  // ---- State ----------------------------------------------------------------
  readonly property string status: hs.urlValid ? hs.status : "offline"
  readonly property bool online: status !== "offline" && status !== "loading" && status !== "unauthorized"
  readonly property bool alarming: status === "failed" || status === "degraded" || status === "unauthorized"
  readonly property int queued: hs.totals.pending
  property double nowMs: Date.now()
  property int rowIndex: 0
  property bool cursorActive: false
  readonly property bool updateAvailable: hs.apiVersion !== "" && updates.latest !== null
    && Model.compareVersions(updates.latest.version, hs.apiVersion) > 0
  readonly property var actionRows: {
    var rows = []
    if (updateAvailable) rows.push("release")
    if (dashboardUrl !== "") rows.push("dashboard")
    rows.push("refresh")
    return rows
  }
  readonly property string currentRow: cursorActive ? actionRows[Math.min(rowIndex, actionRows.length - 1)] : ""

  readonly property string glyph: "󰧑"  // nf-md-brain
  readonly property color barIconColor: online ? barForeground : Qt.darker(barForeground, 1.55)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function num(value, decimals) {
    return Commons.I18n.formatNumber(value, decimals || 0)
  }

  function compactNum(value) {
    var c = Model.compact(value)
    return c.unit === "" ? num(c.value) : num(c.value, c.decimals) + " " + c.unit
  }

  function bytesText(value) {
    var b = Model.bytes(value)
    return num(b.value, b.decimals) + " " + b.unit
  }

  function agoText(timeMs) {
    var a = Model.ago(timeMs, nowMs)
    if (a.unit === "now") return strings.t("ago.now")
    if (a.unit === "never") return ""
    return strings.tn("ago." + a.unit, a.count).arg(num(a.count))
  }

  // A local Date for a "YYYY-MM-DD" UTC bucket, so the label names the same
  // calendar day in every time zone.
  function dayDate(key) {
    var p = Model.dayParts(key)
    return p ? new Date(p.year, p.month - 1, p.day) : new Date()
  }

  function dayLabel(key) {
    return locale.toString(dayDate(key), "ddd")
  }

  function memoryDayText(day) {
    return strings.t("history.dayMemories")
      .arg(locale.toString(dayDate(day.date), "ddd d MMM"))
      .arg(num(day.facts)).arg(num(day.observations))
  }

  function tokenDayText(day) {
    var text = strings.t("history.dayTokens")
      .arg(locale.toString(dayDate(day.date), "ddd d MMM"))
      .arg(compactNum(day.inputTokens)).arg(compactNum(day.outputTokens))
      .arg(strings.tn("history.calls", day.calls).arg(num(day.calls)))
    return day.errors > 0 ? text + " · " + strings.t("history.failed").arg(num(day.errors)) : text
  }

  function tokenSummary() {
    var h = hs.history
    var text = strings.t("history.tokensTotal").arg(compactNum(h.tokens))
      + " · " + strings.tn("history.calls", h.calls).arg(compactNum(h.calls))
    return h.errors > 0 ? text + " · " + strings.t("history.failed").arg(num(h.errors)) : text
  }

  function operationText(op) {
    var kind = op.kind !== "other" ? strings.t("op." + op.kind, op.label) : op.label
    return kind + " · " + op.bank
  }

  function versionText() {
    if (hs.apiVersion === "") return ""
    if (updateAvailable) return strings.t("version.updateAvailable").arg(hs.apiVersion).arg(updates.latest.version)
    if (updates.latest !== null) return strings.t("version.upToDate").arg(hs.apiVersion)
    return hs.apiVersion
  }

  // How long since timeMs, as "3 hours": the server's uptime.
  function durationText(timeMs) {
    var a = Model.ago(timeMs, nowMs)
    if (a.unit === "never") return ""
    if (a.unit === "now") return strings.t("duration.underMinute")
    return strings.tn("duration." + a.unit, a.count).arg(num(a.count))
  }

  function statusLabel() {
    return strings.t("status." + status)
  }

  function metaText() {
    if (!hs.urlValid) return strings.t("meta.invalidUrl")
    if (hs.error === "insecure-url") return strings.t("meta.insecureUrl")
    if (status === "offline") return strings.t("meta.offline").arg(hs.url)
    if (status === "unauthorized") {
      if (usesTokenFile && !hs.hasToken) return strings.t("meta.keyFileUnreadable")
      return hs.hasToken ? strings.t("meta.keyRejected") : strings.t("meta.keyMissing")
    }
    if (hs.error === "redirected") return strings.t("meta.redirected")
    if (hs.error === "banks-unavailable") return strings.t("meta.banksUnavailable")
    if (status === "degraded") return strings.t("meta.degraded")
    if (status === "failed") return failedText()
    if (status === "busy") return strings.tn("meta.queue", queued).arg(num(queued))
    if (status === "idle") return strings.t("meta.idle")
    return ""
  }

  // Failed operations and failed consolidations are counted in different
  // units (operations, memories), so each gets its own words.
  function failedText() {
    var parts = []
    if (hs.totals.failed > 0) parts.push(strings.tn("meta.failed", hs.totals.failed).arg(num(hs.totals.failed)))
    if (hs.totals.failedConsolidation > 0)
      parts.push(strings.tn("meta.failedConsolidation", hs.totals.failedConsolidation).arg(num(hs.totals.failedConsolidation)))
    return parts.join(" · ")
  }

  function tooltip() {
    if (status === "offline") return strings.t("tooltip.offline")
    if (status === "degraded") return strings.t("tooltip.degraded")
    if (status === "unauthorized") return strings.t("tooltip.unauthorized")
    if (status === "loading") return strings.t("tooltip.loading")
    return strings.t("tooltip.status").arg(statusLabel()).arg(num(queued)).arg(num(hs.totals.failed))
  }

  function refresh() {
    hs.refresh(root.opened)
  }

  function openDashboard() {
    if (dashboardUrl === "") return
    // argv, never a shell string: the URL comes from settings.
    Quickshell.execDetached(["xdg-open", dashboardUrl])
    root.close()
  }

  function openRelease() {
    if (!updateAvailable) return
    // Built by Model.release from a validated tag, so always a github.com page.
    Quickshell.execDetached(["xdg-open", updates.latest.url])
    root.close()
  }

  function activate(id) {
    if (id === "release") openRelease()
    else if (id === "dashboard") openDashboard()
    else if (id === "refresh") refresh()
  }

  function moveCursor(dy) {
    cursorActive = true
    rowIndex = Math.max(0, Math.min(actionRows.length - 1, rowIndex + dy))
  }

  onOpenedChanged: if (opened) {
    cursorActive = false
    rowIndex = 0
    nowMs = Date.now()
    hs.refresh(true)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  FileView {
    id: tokenFile
    path: root.apiTokenPath
    watchChanges: true
    printErrors: false
    blockLoading: true
    onPathChanged: root.fileToken = ""
    onLoaded: root.fileToken = Model.cleanToken(tokenFile.text())
    onLoadFailed: root.fileToken = ""
    onFileChanged: reload()
  }

  Service {
    id: hs
    baseUrl: root.apiUrl
    apiToken: root.apiToken
    // With pollInBackground off, startup and settings changes fetch nothing
    // until the panel opens. A click still refreshes.
    autoRefresh: root.pollInBackground || root.opened
    // Each status poll while the panel is open also tops up the charts and
    // the running operations.
    onUpdatedAtChanged: if (root.opened) hs.refreshInsights()
  }

  UpdateCheck {
    id: updates
    active: root.checkForUpdates
  }
  // For tests and for anyone poking at the widget from qs.
  property alias service: hs

  Component.onCompleted: hs.scheduleRefresh(false)

  // Background polling for the bar icon; the open panel polls faster and
  // also reads /metrics. With pollInBackground off, nothing is fetched until
  // the panel opens.
  Timer {
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: root.pollInBackground && !root.opened
    onTriggered: hs.refresh(false)
  }

  Timer {
    interval: 5000
    repeat: true
    running: root.opened
    onTriggered: {
      root.nowMs = Date.now()
      hs.refresh(true)
    }
  }

  Ui.BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    foreground: root.barIconColor
    active: root.alarming
    // The count sits beside the icon on a horizontal bar. A vertical bar has
    // no room for it, so the icon's color carries the state alone.
    labelText: root.showQueueCount && !root.vertical && root.online && root.queued > 0 ? root.compactNum(root.queued) : ""
    tooltipText: root.tooltip()
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) root.refresh()
      else if (buttonCode === Qt.RightButton) root.openDashboard()
      else root.toggle()
    }
  }

  Ui.KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Commons.Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Commons.Style.space(720))

    content: Ui.PanelKeyCatcher {
      id: keyCatcher
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) root.moveCursor(dy)
      }
      onActivateRequested: if (root.cursorActive) root.activate(root.currentRow)
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        var key = t.toLowerCase()
        if (key === "r") root.refresh()
        else if (key === "d") root.openDashboard()
        else if (key === "u") root.openRelease()
      }

      // Every opening starts at the top, not where the last one was scrolled.
      Connections {
        target: root
        function onOpenedChanged() { if (root.opened) panelFlick.contentY = 0 }
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          x: Commons.Style.space(2)
          width: panelFlick.width - Commons.Style.space(4)
          spacing: Commons.Style.space(12)

          Ui.PanelHero {
            width: parent.width
            foreground: root.foreground
            fontFamily: root.fontFamily
            title: strings.t("title") + " · " + root.statusLabel()
            meta: root.metaText()
            // Just the version: a longer note here pushes the status title
            // into an ellipsis. The release notes row announces an update.
            detail: hs.apiVersion !== "" ? "v" + hs.apiVersion : ""
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.glyph
                color: root.alarming ? root.urgent : (root.online ? root.foreground : root.dim)
                font.family: root.fontFamily
                font.pixelSize: root.font.display
              }
            }
          }

          Ui.PanelSeparator { foreground: root.foreground; visible: root.online }

          // ---- Totals ------------------------------------------------------
          GridLayout {
            visible: root.online
            width: parent.width
            columns: 3
            rowSpacing: Commons.Style.space(10)
            columnSpacing: Commons.Style.space(8)

            StatTile { label: strings.t("stat.queue"); value: root.compactNum(hs.totals.pending); highlight: hs.totals.pending > 0 }
            StatTile { label: strings.t("stat.failed"); value: root.compactNum(hs.totals.failed); warn: hs.totals.failed > 0 }
            StatTile {
              label: strings.t("stat.consolidation")
              value: root.compactNum(hs.totals.pendingConsolidation)
              // Memories whose consolidation failed: a count of their own,
              // apart from failed operations in the Failed tile.
              note: hs.totals.failedConsolidation > 0
                ? strings.t("stat.consolidationFailed").arg(root.compactNum(hs.totals.failedConsolidation)) : ""
            }
            StatTile { label: strings.t("stat.memories"); value: root.compactNum(hs.totals.memories) }
            StatTile { label: strings.t("stat.observations"); value: root.compactNum(hs.totals.observations) }
            StatTile { label: strings.t("stat.documents"); value: root.compactNum(hs.totals.documents) }
          }

          Ui.PanelSeparator {
            foreground: root.foreground
            visible: root.online && (hs.history.memoryAvailable || hs.running.length > 0)
          }

          // ---- Last 7 days -------------------------------------------------
          Column {
            visible: root.online && hs.history.memoryAvailable
            width: parent.width
            spacing: Commons.Style.space(14)

            Ui.PanelSectionHeader {
              text: strings.t("section.history")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            BarChart {
              title: strings.t("history.memories")
              days: hs.history.days
              maxValue: hs.history.maxMemories
              lowerKey: "facts"
              upperKey: "observations"
              summary: strings.t("history.memoriesTotal").arg(root.compactNum(hs.history.memories))
              describe: function(day) { return root.memoryDayText(day) }
              legend: [
                { color: root.markColor, label: strings.t("history.facts"), value: root.compactNum(hs.history.facts) },
                { color: root.markColorLight, label: strings.t("history.observations"), value: root.compactNum(hs.history.observations) }
              ]
            }

            BarChart {
              visible: hs.history.llmAvailable
              title: strings.t("history.tokens")
              days: hs.history.days
              maxValue: hs.history.maxTokens
              lowerKey: "tokens"
              flagKey: "errors"
              summary: root.tokenSummary()
              describe: function(day) { return root.tokenDayText(day) }
            }
          }

          // ---- Running now -------------------------------------------------
          Column {
            visible: root.online && hs.running.length > 0
            width: parent.width
            spacing: Commons.Style.space(8)

            Ui.PanelSectionHeader {
              text: strings.t("section.running")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              model: hs.running
              OperationRow {
                required property var modelData
                width: parent.width
                op: modelData
              }
            }
          }

          Ui.PanelSeparator { foreground: root.foreground }

          // ---- Actions -----------------------------------------------------
          Column {
            width: parent.width
            spacing: Commons.Style.space(2)

            ActionRow {
              visible: root.updateAvailable
              rowId: "release"
              glyphText: "󰚰"  // nf-md-update
              label: root.updateAvailable ? strings.t("action.release").arg(updates.latest.version) : ""
              hint: "U"
            }
            ActionRow {
              visible: root.dashboardUrl !== ""
              rowId: "dashboard"
              glyphText: "󰖟"  // nf-md-web
              label: strings.t("action.dashboard")
              hint: "D"
            }
            ActionRow {
              rowId: "refresh"
              glyphText: "󰑐"  // nf-md-refresh
              label: strings.t("action.refresh")
              hint: "R"
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            text: hs.loading && !hs.loaded ? strings.t("footer.refreshing")
              : (hs.updatedAt > 0 ? strings.t("footer.updated").arg(root.agoText(hs.updatedAt)) : "")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: root.font.caption
          }

          Ui.PanelSeparator { foreground: root.foreground; visible: root.online }

          // ---- Banks -------------------------------------------------------
          Column {
            visible: root.online
            width: parent.width
            spacing: Commons.Style.space(8)

            Ui.PanelSectionHeader {
              text: strings.t("section.banks")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              visible: hs.banks.length === 0
              textFormat: Text.PlainText
              text: strings.t("banks.none")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: root.font.body
            }

            Repeater {
              model: hs.banks
              BankRow {
                required property var modelData
                width: parent.width
                bank: modelData
              }
            }
          }

          Ui.PanelSeparator { foreground: root.foreground; visible: root.online }

          // ---- Server ------------------------------------------------------
          Column {
            visible: root.online
            width: parent.width
            spacing: Commons.Style.space(6)

            Ui.PanelSectionHeader {
              text: strings.t("section.server")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            InfoRow {
              visible: hs.apiVersion !== ""
              label: strings.t("server.version")
              value: root.versionText()
            }
            InfoRow {
              visible: hs.metrics.startedAt > 0
              label: strings.t("server.uptime")
              value: root.durationText(hs.metrics.startedAt)
            }
            InfoRow {
              label: strings.t("server.database")
              value: hs.health.poolWaiting > 0
                ? strings.t("server.databaseWaiting").arg(root.num(hs.health.poolInUse)).arg(root.num(hs.health.poolMax)).arg(root.num(hs.health.poolWaiting))
                : strings.t("server.databaseValue").arg(root.num(hs.health.poolInUse)).arg(root.num(hs.health.poolMax))
              warn: hs.health.poolWaiting > 0
            }
            InfoRow {
              visible: hs.metrics.available
              label: strings.t("server.memory")
              value: root.bytesText(hs.metrics.rssBytes)
            }
            InfoRow {
              visible: hs.metrics.available && !hs.history.llmAvailable
              label: strings.t("server.llmCalls")
              value: hs.metrics.llmFailures > 0
                ? strings.t("server.llmCallsFailed").arg(root.compactNum(hs.metrics.llmCalls)).arg(root.compactNum(hs.metrics.llmFailures))
                : root.compactNum(hs.metrics.llmCalls)
              warn: hs.metrics.llmFailures > 0
            }
            InfoRow {
              visible: hs.metrics.available && !hs.history.llmAvailable
              label: strings.t("server.tokens")
              value: root.compactNum(hs.metrics.inputTokens) + " / " + root.compactNum(hs.metrics.outputTokens)
            }
            InfoRow {
              visible: !hs.metrics.available
              label: strings.t("server.metricsUnavailable")
              value: ""
            }
          }
        }
      }
    }
  }

  // ---- Components -----------------------------------------------------------

  component StatTile: Column {
    property string label: ""
    property string value: ""
    property bool highlight: false
    property bool warn: false
    property string note: ""
    Layout.fillWidth: true
    Layout.preferredWidth: 1
    spacing: Commons.Style.space(2)

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: parent.value
      elide: Text.ElideRight
      color: parent.warn ? root.urgent : root.foreground
      font.family: root.fontFamily
      font.pixelSize: root.font.title
      font.bold: parent.highlight || parent.warn
    }
    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: parent.label
      elide: Text.ElideRight
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: root.font.caption
    }
    Text {
      width: parent.width
      visible: text !== ""
      textFormat: Text.PlainText
      text: parent.note
      elide: Text.ElideRight
      color: root.urgent
      font.family: root.fontFamily
      font.pixelSize: root.font.caption
    }
  }

  component InfoRow: Item {
    id: infoRow
    property string label: ""
    property string value: ""
    property bool warn: false
    width: parent ? parent.width : 0
    implicitHeight: Math.max(labelText.implicitHeight, valueText.implicitHeight)

    Text {
      id: labelText
      anchors.left: parent.left
      anchors.right: valueText.left
      anchors.rightMargin: Commons.Style.space(8)
      textFormat: Text.PlainText
      text: infoRow.label
      elide: Text.ElideRight
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: root.font.body
    }
    Text {
      id: valueText
      anchors.right: parent.right
      textFormat: Text.PlainText
      text: infoRow.value
      color: infoRow.warn ? root.urgent : root.foreground
      font.family: root.fontFamily
      font.pixelSize: root.font.body
    }
  }

  component BankRow: Column {
    id: bankRow
    property var bank: ({})
    readonly property bool busy: bank.pending > 0
    readonly property bool hasFailures: bank.failed > 0 || bank.failedConsolidation > 0
    spacing: Commons.Style.space(1)

    Item {
      width: parent.width
      implicitHeight: Math.max(bankName.implicitHeight, bankCount.implicitHeight)

      Text {
        id: bankName
        anchors.left: parent.left
        anchors.right: bankCount.left
        anchors.rightMargin: Commons.Style.space(8)
        textFormat: Text.PlainText
        text: bankRow.bank.name
        elide: Text.ElideMiddle
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
      Text {
        id: bankCount
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: strings.tn("bank.memories", bankRow.bank.memories).arg(root.compactNum(bankRow.bank.memories))
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
    }

    Text {
      width: parent.width
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: bankRow.hasFailures ? root.urgent : root.dim
      font.family: root.fontFamily
      font.pixelSize: root.font.caption
      text: {
        if (!bankRow.bank.statsOk) return strings.t("bank.statsUnavailable")
        var parts = []
        if (bankRow.busy) parts.push(strings.t("bank.pending").arg(root.num(bankRow.bank.pending)))
        if (bankRow.bank.failed > 0) parts.push(strings.t("bank.failed").arg(root.num(bankRow.bank.failed)))
        if (bankRow.bank.failedConsolidation > 0)
          parts.push(strings.t("bank.failedConsolidation").arg(root.num(bankRow.bank.failedConsolidation)))
        parts.push(bankRow.bank.lastWriteAt > 0
          ? strings.t("bank.lastWrite").arg(root.agoText(bankRow.bank.lastWriteAt))
          : strings.t("bank.noWrites"))
        return parts.join(" · ")
      }
    }
  }

  // Seven daily bars, oldest on the left, with an optional second series
  // stacked on top and an optional flag (failed calls) above a bar. One
  // series per chart and one scale: a second measure gets its own chart.
  // Hovering a day swaps the summary for that day's numbers.
  component BarChart: Column {
    id: chart
    property string title: ""
    property var days: []
    property double maxValue: 0
    property string lowerKey: ""
    property string upperKey: ""
    property string flagKey: ""
    property string summary: ""
    property var describe: function(day) { return "" }
    // [{ color, label, value }]; shown for two series, a single one is named by the title.
    property var legend: []
    property int hovered: -1
    readonly property int plotHeight: Commons.Style.space(46)
    readonly property int gap: Commons.Style.space(6)
    readonly property int flagSpace: flagKey !== "" ? Commons.Style.space(6) : 0
    width: parent ? parent.width : 0
    spacing: Commons.Style.space(5)

    function barHeight(value) {
      if (!(value > 0) || !(maxValue > 0)) return 0
      // A non-zero day always shows; 2px is the thinnest legible mark.
      return Math.max(2, Math.round(value / maxValue * (plotHeight - flagSpace)))
    }

    Item {
      width: parent.width
      implicitHeight: Math.max(chartTitle.implicitHeight, chartSummary.implicitHeight)

      Text {
        id: chartTitle
        anchors.left: parent.left
        textFormat: Text.PlainText
        text: chart.title
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
      Text {
        id: chartSummary
        anchors.left: chartTitle.right
        anchors.leftMargin: Commons.Style.space(10)
        anchors.right: parent.right
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        elide: Text.ElideLeft
        text: chart.hovered >= 0 && chart.hovered < chart.days.length ? chart.describe(chart.days[chart.hovered]) : chart.summary
        color: chart.hovered >= 0 ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: root.font.caption
      }
    }

    Item {
      id: plot
      width: parent.width
      height: chart.plotHeight
      readonly property real slot: (width - chart.gap * Math.max(0, chart.days.length - 1)) / Math.max(1, chart.days.length)

      // Baseline: recessive, so the bars carry the eye.
      Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: 1
        color: Commons.Util.alpha(root.foreground, 0.15)
      }

      Repeater {
        model: chart.days
        Item {
          id: slotItem
          required property var modelData
          required property int index
          readonly property int lowerHeight: chart.barHeight(modelData[chart.lowerKey])
          readonly property int upperHeight: chart.upperKey !== "" ? chart.barHeight(modelData[chart.upperKey]) : 0
          readonly property bool flagged: chart.flagKey !== "" && modelData[chart.flagKey] > 0
          readonly property bool isHovered: chart.hovered === index
          x: index * (plot.slot + chart.gap)
          width: plot.slot
          height: plot.height

          Rectangle {
            anchors.fill: parent
            radius: Commons.Style.space(3)
            color: slotItem.isHovered ? root.hoverFill : "transparent"
          }

          Rectangle {
            id: lowerBar
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(4, Math.round(parent.width * 0.55))
            height: slotItem.lowerHeight
            visible: height > 0
            radius: Math.min(2, height / 2)
            color: root.markColor
          }
          Rectangle {
            id: upperBar
            // A 2px gap separates the stacked segments.
            anchors.bottom: lowerBar.visible ? lowerBar.top : parent.bottom
            anchors.bottomMargin: lowerBar.visible ? 2 : 0
            anchors.horizontalCenter: parent.horizontalCenter
            width: lowerBar.width
            height: slotItem.upperHeight
            visible: height > 0
            radius: Math.min(2, height / 2)
            color: root.markColorLight
          }
          // Failed calls that day: a dot in the urgent color above the bar.
          // The summary and the hover text say it in words too.
          Rectangle {
            visible: slotItem.flagged
            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max(0, parent.height - slotItem.lowerHeight - slotItem.upperHeight - height - 3)
            width: Commons.Style.space(4)
            height: width
            radius: width / 2
            color: root.urgent
          }

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            onContainsMouseChanged: {
              if (containsMouse) chart.hovered = slotItem.index
              else if (chart.hovered === slotItem.index) chart.hovered = -1
            }
          }
        }
      }
    }

    Item {
      width: parent.width
      implicitHeight: dayMetrics.implicitHeight
      Text { id: dayMetrics; visible: false; text: "M"; font.family: root.fontFamily; font.pixelSize: root.font.caption }

      Repeater {
        model: chart.days
        Text {
          required property var modelData
          required property int index
          x: index * (plot.slot + chart.gap)
          width: plot.slot
          horizontalAlignment: Text.AlignHCenter
          textFormat: Text.PlainText
          elide: Text.ElideRight
          text: root.dayLabel(modelData.date)
          // Today is the last bar; its label is the one in full ink.
          color: index === chart.days.length - 1 || chart.hovered === index ? root.foreground : root.dim
          font.family: root.fontFamily
          font.pixelSize: root.font.caption
        }
      }
    }

    Row {
      visible: chart.legend.length >= 2
      spacing: Commons.Style.space(14)
      Repeater {
        model: chart.legend
        Row {
          id: legendItem
          required property var modelData
          spacing: Commons.Style.space(5)
          Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: Commons.Style.space(8)
            height: width
            radius: 2
            color: legendItem.modelData.color
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: legendItem.modelData.label + " " + legendItem.modelData.value
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: root.font.caption
          }
        }
      }
    }
  }

  // One operation the server is working on now, with its progress when the
  // server reports one (consolidation does, as processed of total).
  component OperationRow: Column {
    id: opRow
    property var op: ({})
    readonly property bool hasProgress: op.total > 0
    spacing: Commons.Style.space(3)

    Item {
      width: parent.width
      implicitHeight: Math.max(opName.implicitHeight, opCount.implicitHeight)
      Text {
        id: opName
        anchors.left: parent.left
        anchors.right: opCount.left
        anchors.rightMargin: Commons.Style.space(8)
        textFormat: Text.PlainText
        text: root.operationText(opRow.op)
        elide: Text.ElideMiddle
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
      Text {
        id: opCount
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: opRow.hasProgress ? strings.t("op.progress").arg(root.num(opRow.op.processed)).arg(root.num(opRow.op.total)) : ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
    }

    Rectangle {
      visible: opRow.hasProgress
      width: parent.width
      height: Commons.Style.space(4)
      radius: height / 2
      color: Commons.Util.alpha(root.foreground, 0.12)
      Rectangle {
        width: parent.width * Math.min(1, opRow.op.processed / Math.max(1, opRow.op.total))
        height: parent.height
        radius: parent.radius
        color: root.markColor
      }
    }

    Text {
      width: parent.width
      visible: text !== ""
      textFormat: Text.PlainText
      elide: Text.ElideRight
      text: {
        var parts = []
        if (opRow.op.stage !== "") parts.push(opRow.op.stage)
        if (opRow.op.startedAt > 0) parts.push(strings.t("op.started").arg(root.agoText(opRow.op.startedAt)))
        return parts.join(" · ")
      }
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: root.font.caption
    }
  }

  component ActionRow: Rectangle {
    id: actionRow
    property string rowId: ""
    property string glyphText: ""
    property string label: ""
    property string hint: ""
    readonly property bool hasCursor: root.currentRow === rowId
    width: parent ? parent.width : 0
    implicitHeight: Math.max(Commons.Style.space(30), rowLabel.implicitHeight + Commons.Style.space(10))
    radius: Commons.Style.space(4)
    color: hasCursor ? root.selectedFill : (rowMouse.containsMouse ? root.hoverFill : "transparent")

    Row {
      anchors.left: parent.left
      anchors.leftMargin: Commons.Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Commons.Style.space(10)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: actionRow.glyphText
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: root.font.icon
      }
      Text {
        id: rowLabel
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: actionRow.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: root.font.body
      }
    }

    Text {
      anchors.right: parent.right
      anchors.rightMargin: Commons.Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: actionRow.hint
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: root.font.caption
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.activate(actionRow.rowId)
    }
  }
}
