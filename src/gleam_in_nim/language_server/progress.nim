## port-of: language-server/src/progress.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors

## Progress the server reports to the editor while it works.
import std/json
import ../lsp_server

const downloadingToken = "downloading-dependencies"

type
  ProgressReporter* = ref object of RootObj
    ## `ProgressReporter`: told when compiling and downloading start and end.

method compilationStarted*(self: ProgressReporter) {.base.} = discard
method compilationFinished*(self: ProgressReporter) {.base.} = discard
method dependencyDownloadingStarted*(self: ProgressReporter) {.base.} = discard
method dependencyDownloadingFinished*(self: ProgressReporter) {.base.} = discard

type
  ConnectionProgressReporter* = ref object of ProgressReporter
    ## Used to publish progress notifications to the client without waiting for
    ## the usual request-response loop of the language server.
    connection: Connection

proc endMessage(): JsonNode =
  ## `WorkDoneProgressEnd { message: None }` as a JSON value.
  %*{"kind": "end"}

proc beginMessage(title: string): JsonNode =
  ## `WorkDoneProgressBegin` with `cancellable: Some(false)` as a JSON value.
  %*{"cancellable": false, "kind": "begin", "title": title}

proc createToken(token: string, connection: Connection) =
  let request = Request(id: requestId("create-token--" & token),
                        `method`: "window/workDoneProgress/create",
                        params: %*{"token": token})
  connection.sender.send toMessage(request)

proc newConnectionProgressReporter*(connection: Connection,
                                    initialiseParams: JsonNode): ConnectionProgressReporter =
  ## We don't actually need the initialise parameters but we take them anyway
  ## to ensure that this object is only created after the server has been
  ## initialised. If it was created before then the creation of the progress
  ## token would fail.
  createToken(downloadingToken, connection)
  ConnectionProgressReporter(connection: connection)

proc sendNotification(self: ConnectionProgressReporter, token: string, workDone: JsonNode) =
  let notification = Notification(`method`: "$/progress",
                                  params: %*{"token": token, "value": workDone})
  self.connection.sender.send toMessage(notification)

method compilationStarted*(self: ConnectionProgressReporter) =
  # Do nothing. This is only used for tests currently.
  # In future we could make this emit a message to the client if compilation is taking a
  # long time.
  discard

method compilationFinished*(self: ConnectionProgressReporter) =
  # Do nothing. This is only used for tests currently.
  discard

method dependencyDownloadingStarted*(self: ConnectionProgressReporter) =
  let title = "Downloading Gleam dependencies"
  self.sendNotification(downloadingToken, beginMessage(title))

method dependencyDownloadingFinished*(self: ConnectionProgressReporter) =
  self.sendNotification(downloadingToken, endMessage())
