import Foundation
import Synchronization
import TestSupport
import Testing

// iOS starts no other program.
#if !os(iOS)
  /// What the tests that start a program need of TestSupport's `Child`.
  @Suite(.timeLimit(.minutes(testLimitInMinutes))) struct ChildTests {
    @Test func theOutputOfAChildEndsOnceTheChildClosesIt() async throws {
      // it stays, stopped, so that only its close can end the output
      let child = try Child("/bin/sh", arguments: ["-c", "exec 1>&-; kill -STOP $$"])
      #expect(try await child.nextLine() == nil)
      _ = try child.kill()
    }

    /// Of TestSupport's `standardError`, by which the exit tests read what their programs wrote.
    @Test func anExitTestWithNoStandardErrorSaysHowItsProgramEnded() throws {
      let failure = #expect(throws: TestSupportFailure.self) {
        _ = try standardError([], endedBy: ExitStatus.signal(SIGTRAP))
      }
      let wanted = "ended by \(ExitStatus.signal(SIGTRAP)), and no byte of its standard error came"
      #expect(failure?.description.contains(wanted) == true, "\(String(describing: failure))")
      #expect(
        try standardError(Array("words".utf8), endedBy: ExitStatus.exitCode(1)) == "words")
    }

    /// The program stays, stopped, in the middle of a line.
    @Test func aLineThatDoesNotComeEndsTheWaitAndKillsTheProgram() async throws {
      try await withScratch { folder in
        let writing = try NamedPipe(in: folder)
        let child = try Child(
          "/bin/sh",
          arguments: ["-c", "exec 3>'\(writing.path)'; printf part; echo >&3; kill -STOP $$"])
        // the patience begins after it: a pipe not open yet looks as one whose program was killed
        do { try await writing.untilAProgramWroteALine() } catch {
          _ = try child.kill()
          throw error
        }
        let late = await #expect(throws: NeverHappened.self) {
          _ = try await child.nextLine(within: .milliseconds(100))
        }
        #expect(late?.event == "a line that /bin/sh prints (of it, it had printed \"part\")")
        #expect(late?.file == "OneSQLiteAcceptanceTests/ChildTests.swift")
        try await writing.untilNoProgramWrites()
      }
    }

    /// The end of the output was taken by the first of its waits, and no second one comes.
    /// macOS tells of a stop where the end alone was asked for: taken for the end, it would hold this test for good.
    @Test func aProgramThatClosedItsOutputAndStaysIsKilledWhereItsOwnPatienceRunsOut() async throws
    {
      let child = try Child("/bin/sh", arguments: ["-c", "exec 1>&-; kill -STOP $$"])
      // the output has ended before the patience begins
      #expect(try await child.nextLine() == nil)
      let began = ContinuousClock.now
      await #expect(throws: NeverHappened.self) {
        try await onAThreadOfItsOwn {
          _ = try child.toItsEnd(within: .seconds(1), awaiting: "the end of sh")
        }
      }
      #expect(ContinuousClock.now - began < .seconds(patienceInSeconds))
    }

    /// A descriptor that was closed may be another file's by the time it is read.
    @Test(arguments: [false, true])
    func aLineAskedOfAProgramThatWasEndedStopsTheTestsAndNamesTheCall(_ isAwaited: Bool)
      async throws
    {
      let stopped: ExitTest.Result
      if isAwaited {
        stopped = try await #require(
          processExitsWith: .failure, observing: [\.standardErrorContent]
        ) {
          let child = try Child("/bin/sh", arguments: ["-c", "exit 0"])
          _ = try child.toItsEnd(within: patience, awaiting: "the end of sh")
          _ = try await child.nextLine()
        }
      } else {
        stopped = try await #require(
          processExitsWith: .failure, observing: [\.standardErrorContent]
        ) {
          let child = try Child("/bin/sh", arguments: ["-c", "exit 0"])
          _ = try child.kill()
          _ = try await child.nextLine()
        }
      }
      let said = try standardError(stopped.standardErrorContent, endedBy: stopped.exitStatus)
      #expect(
        said.contains("Child's nextLine(), called at OneSQLiteAcceptanceTests/ChildTests.swift:"),
        "ended by \(stopped.exitStatus), it says: \(said)")
    }

    /// The one that took another group holds the output open past the kill, and ends once it is told: a kill does not close
    /// under a read that waits.
    @Test func aKillWhileALineIsAwaitedLeavesTheOutputOpenUntilTheReadHasEnded() async throws {
      try await withScratch { folder in
        let go = try GoAhead(in: folder)
        defer { go.end() }
        let child = try Child(
          "/usr/bin/perl",
          arguments: [
            "-e",
            "$| = 1; if (!fork) { setpgrp(0, 0); \(GoAhead.opened); print qq(started\\n); print qq(late\\n) if <F>; exit } wait",
            go.path,
          ])
        try #require(try await child.nextLine() == "started")
        let (answers, order) = (Events(), CallOrder())
        let reading = Task(executorPreference: order) {
          answers.add(try await child.nextLine() ?? "the end")
        }
        // the read has begun once that returns: the line was asked for before the kill
        await order.allCalled()
        _ = try child.kill()
        try go.give()
        try await reading.value
        #expect(answers.list == ["late"])
      }
    }

    /// `kill()` is called once the patience is over and before the wait looks whether the program is its own to end, and a program in
    /// another group keeps the output open. The pid may be another program's by then, so the wait that gives up may neither signal it
    /// nor wait for it. A second wait fails here; a signal to the pid, which is nobody's by then, would not be seen.
    @Test func aLineThatDoesNotComeAfterAKillEndsTheWaitAndNoOtherProgram() async throws {
      try await withScratch { folder in
        let go = try GoAhead(in: folder)
        defer { go.end() }
        let writing = try NamedPipe(in: folder)
        let child = try Child(
          "/usr/bin/perl",
          arguments: [
            "-e",
            "$| = 1; if (!fork) { setpgrp(0, 0); \(GoAhead.opened); open(W, '>', $ARGV[1]) or die; print qq(started\\n); <F>; exit } wait",
            go.path, writing.path,
          ])
        try #require(try await child.nextLine() == "started")
        let late = await #expect(throws: NeverHappened.self) {
          _ = try await child.nextLine(
            within: .milliseconds(10), beforeGivingUp: { _ = try child.kill() })
        }
        #expect(late?.event == "a line that /usr/bin/perl prints (of it, it had printed \"\")")
        // the program in the other group lives until it has its line
        try go.give()
        try await writing.untilNoProgramWrites()
      }
    }

    /// In a process of its own, as it changes what a signal does. A signal that the process gets says nothing of the output.
    #if os(Linux)
      @Test func aReadThatASignalCutShortGoesOn() async {
        await #expect(processExitsWith: .success) {
          try await withScratch { folder in
            let go = try GoAhead(in: folder)
            defer { go.end() }
            let child = try Child(
              "/usr/bin/perl",
              arguments: ["-e", "\(GoAhead.opened); print qq(said\\n) if <F>", go.path])
            let answers = Events()
            let ended = DispatchSemaphore(value: 0)
            // the threads of the tests block the signal, and a thread that one of them starts does too
            Thread {
              takeSIGUSR1OnThisThread()
              do {
                let end = try child.toItsEnd(within: patience, awaiting: "the end of perl")
                answers.add("\(end.status) \(end.printed)")
              } catch { answers.add("\(error)") }
              ended.signal()
            }.start()
            try await cutShortByASignal("a read of a pipe", threadThatReadsAPipe)
            try go.give()
            try await waitOffPool(for: ended, awaiting: "the end of the output of perl")
            #expect(answers.list == ["0 said\n"])
          }
        }
      }

      /// In a process of its own, for the same reason. The wait before that read, for the output to have something, goes on too.
      @Test func aWaitForALineThatASignalCutShortGoesOn() async {
        await #expect(processExitsWith: .success) {
          try await withScratch { folder in
            let go = try GoAhead(in: folder)
            defer { go.end() }
            let child = try Child(
              "/usr/bin/perl",
              arguments: ["-e", "\(GoAhead.opened); print qq(said\\n) if <F>", go.path])
            let reading = Task {
              // what waits for the line is a thread that `nextLine()` starts before it first suspends, so from this one: it takes the
              // signals that this one takes
              takeSIGUSR1OnThisThread()
              return try await child.nextLine()
            }
            try await cutShortByASignal("a poll", threadThatPolls)
            try go.give()
            #expect(try await reading.value == "said")
            _ = try child.kill()
          }
        }
      }
    #endif

    /// The threads that run the tests block SIGALRM, by which a program that a test left ends by itself.
    @Test func aProgramHasNoSignalBlocked() async throws {
      let ended = try await toItsEnd("kill -ALRM $$; echo it goes on", within: patience)
      #expect(ended.printed == "")
      #expect(ended.status == SIGALRM)
    }

    /// In a process of its own, whose limit on open files it lowers. A -1 that was kept would be given to each later program.
    @Test func aFirstOpenOfDevNullThatFailsIsThrownAndNothingIsKeptOfIt() async {
      await #expect(processExitsWith: .success) {
        var limit = rlimit()
        #if canImport(Glibc)
          let openFiles = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        #else
          let openFiles = RLIMIT_NOFILE
        #endif
        try #require(unsafe getrlimit(openFiles, &limit) == 0)
        var none = limit
        none.rlim_cur = 0
        try #require(unsafe setrlimit(openFiles, &none) == 0)
        let refused = #expect(throws: TestSupportFailure.self) {
          _ = try Child("/bin/sh", arguments: ["-c", "exit 0"])
        }
        try #require(unsafe setrlimit(openFiles, &limit) == 0)
        #expect(
          refused?.description.contains("open() failed with errno \(EMFILE)") == true,
          "\(String(describing: refused))")
        let child = try Child("/bin/sh", arguments: ["-c", "exit 3"])
        #expect(try child.toItsEnd(within: patience, awaiting: "the end of sh").status == 3)
      }
    }

    @Test func aProgramsOutputAndErrorsComeInOneTextWithTheStatusItEndedWith() async throws {
      let ended = try await toItsEnd("echo a; echo b >&2; echo c; exit 3", within: patience)
      #expect(ended.printed == "a\nb\nc\n")
      #expect(ended.status == 3)
    }

    /// As a compiler that crashes: a status of 0 would say that it built.
    @Test func aProgramThatASignalEndedHasTheSignalAsItsStatus() async throws {
      let ended = try await toItsEnd("kill -KILL $$", within: patience)
      #expect(ended.status == SIGKILL)
    }

    @Test func aProgramThatDoesNotEndIsKilledWhereThePatienceRunsOut() async throws {
      try await withScratch { folder in
        let writing = try NamedPipe(in: folder)
        let child = try Child(
          "/bin/sh",
          arguments: ["-c", "echo said; exec 3>'\(writing.path)'; echo >&3; kill -STOP $$"],
          joiningErrors: true)
        // the patience begins after it: a pipe not open yet looks as one whose program was killed
        do { try await writing.untilAProgramWroteALine() } catch {
          _ = try child.kill()
          throw error
        }
        let late = await #expect(throws: NeverHappened.self) {
          try await onAThreadOfItsOwn {
            _ = try child.toItsEnd(within: .milliseconds(100), awaiting: "the end of sh")
          }
        }
        #expect(late?.event == "the end of sh (it had printed \"said\\n\")")
        try await writing.untilNoProgramWrites()
      }
    }

    /// It joins the group of the tests. Where nothing kills it, it exits by itself once `patience` is over, and `kill` gives 0.
    @Test func aProgramThatLeftItsGroupIsKilledToo() async throws {
      let child = try Child(
        "/usr/bin/perl",
        arguments: [
          "-e",
          "$| = 1; setpgrp(0, getpgrp(getppid)) or die $!; print getpgrp == $$ ? 'stayed' : 'left', qq(\\n); select(undef, undef, undef, \(patienceInSeconds))",
        ], joiningErrors: true)
      let said = try await child.nextLine()
      #expect(try child.kill() == SIGKILL)
      #expect(said == "left")
    }

    /// In a process of its own, whose children the system forgets as they end. A status of 0 would say that it ended well.
    @Test func aProgramWhoseEndTheSystemDoesNotTellIsAnError() async {
      await #expect(processExitsWith: .success) {
        _ = signal(SIGCHLD, SIG_IGN)
        for end in [
          { try $0.kill() },
          { try $0.toItsEnd(within: patience, awaiting: "the end of sh").status },
        ] as [(Child) throws -> Int32] {
          let child = try Child("/bin/sh", arguments: ["-c", "exit 3"])
          let failure = #expect(throws: TestSupportFailure.self) { try end(child) }
          #expect(
            failure?.description.contains(
              "gave -1 with errno \(ECHILD), \(unsafe String(cString: strerror(ECHILD))), wanted ")
              == true)
        }
      }
    }

    /// With the core limit raised right before: many a shell has 0, by which nothing would be seen here. Not in a process of its own,
    /// to which Swift Testing gives a limit of 1 byte on Linux that nothing raises again. A core file has the name and the place that the machine's `core_pattern` gives it, so the limit that the program has is what is asked first.
    @Test func aProgramThatATrapEndsHasACoreLimitOfZeroAndLeavesNoCoreFile() async throws {
      try await withScratch { folder in
        let said = try await onAThreadOfItsOwn {
          try Child(
            "/bin/sh",
            arguments: ["-c", "cd \"$1\" && ulimit -S -c; kill -ILL $$", "sh", folder.path],
            joiningErrors: true, raisingTheCoreLimitBefore: true
          ).toItsEnd(within: patience, awaiting: "the end of sh")
        }
        #expect(said.printed == "0\n")
        #expect(said.status == SIGILL)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [])
      }
    }

    /// In a folder of its own, and with its core limit raised to what the machine lets it have. By an error that left its main.swift
    /// Swift would end it by a trap, signal 4 or 5, and the system would write a core file for that.
    @Test func aRefusedCrashChildEndsByAStatusOfItsOwnAndLeavesNoFile() async throws {
      try await withScratch { folder in
        let path = folder.appending(path: "taken.db").path
        try Data("taken".utf8).write(to: URL(filePath: path))
        let ended = try await onAThreadOfItsOwn {
          [program = try productsFolder().appending(path: "OneSQLiteCrashChild").path] in
          try Child(
            "/bin/sh",
            arguments: [
              "-c",
              "cd \"$1\" && ulimit -S -c \"$(ulimit -H -c)\" && echo \"core limit $(ulimit -S -c)\" && exec \"$2\" taken.db",
              "sh", folder.path, program,
            ], joiningErrors: true
          ).toItsEnd(within: patience, awaiting: "the end of a refused OneSQLiteCrashChild")
        }
        #expect(ended.status == 3, "a signal's number stands here too: it printed \(ended.printed)")
        #expect(ended.printed.contains("something is at `taken.db` already"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["taken.db"])
        if ended.printed.hasPrefix("core limit 0\n") {
          print(
            "aRefusedCrashChildEndsByAStatusOfItsOwnAndLeavesNoFile: this machine's hard core limit is 0, so no core file could be written here, and the status alone was held"
          )
        }
      }
    }

    @Test func aSecondEndOfAProgramStopsTheTestsAndNamesTheCall() async throws {
      let killed = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) {
        let child = try Child("/bin/sh", arguments: ["-c", "exit 0"])
        _ = try child.toItsEnd(within: patience, awaiting: "the end of sh")
        _ = try child.kill()
      }
      let awaited = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) {
        let child = try Child("/bin/sh", arguments: ["-c", "exit 0"])
        _ = try child.kill()
        _ = try child.toItsEnd(within: patience, awaiting: "the end of sh")
      }
      // each half says by itself that no standard error came, where the other's did not
      for (stopped, call) in [(killed, "kill()"), (awaited, "toItsEnd(within:awaiting:)")] {
        do {
          let said = try standardError(stopped.standardErrorContent, endedBy: stopped.exitStatus)
          #expect(
            said.contains("Child's \(call), called at OneSQLiteAcceptanceTests/ChildTests.swift:"),
            "of \(call), ended by \(stopped.exitStatus), it says: \(said)")
          #expect(
            said.contains("found /bin/sh ended by an earlier kill() or toItsEnd"),
            "of \(call), ended by \(stopped.exitStatus), it says: \(said)")
        } catch { Issue.record(error, "of \(call)") }
      }
    }

    /// As a shell's own programs, which stay in its process group; one that takes a group of its own is not reached. The one
    /// here waits for a line that nobody writes: one that had stopped, the system would end by itself once its parent is gone.
    @Test func aProgramIsKilledWithTheOneItStarted() async throws {
      try await withScratch { folder in
        let writing = try NamedPipe(in: folder)
        let child = try Child(
          "/bin/sh",
          arguments: [
            "-c",
            "/bin/sh -c 'exec 3<>\"\(writing.path)\"; echo started; read line <&3'; echo ended",
          ], joiningErrors: true)
        let said = try await child.nextLine()
        #expect(try child.kill() == SIGKILL)
        #expect(said == "started")
        try await writing.untilNoProgramWrites()
      }
    }

    /// Of `shell(_:in:)`, by which the tests run the commands of README. The folder has a quote and a space in its name.
    @Test func aCommandThatFailsIsThrownWithItsStatusAndWhatItPrinted() async throws {
      try await withScratch { scratch in
        let folder = scratch.appending(path: "it's here")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try await shell("basename \"$PWD\"", in: folder) == "it's here\n")
        for (command, status) in [("echo said; exit 3", 3), ("false | echo said", 1)] {
          let failure = await #expect(throws: TestSupportFailure.self) {
            _ = try await shell(command, in: folder)
          }
          #expect(
            failure?.description.contains("ended with \(status) and printed \"said\\n\"") == true,
            "\(String(describing: failure))")
        }
      }
    }

    private func toItsEnd(_ script: String, within patience: DispatchTimeInterval) async throws
      -> Child.Ended
    {
      try await onAThreadOfItsOwn {
        try Child("/bin/sh", arguments: ["-c", script], joiningErrors: true)
          .toItsEnd(within: patience, awaiting: "the end of sh")
      }
    }
  }

  #if os(Linux)
    /// A handler of a signal may do no more than this note. Swift has no name for the call that gives the number of a thread.
    private let threadThatTookTheSignal = Atomic<pid_t>(0)
    private let numberOfThisThread = unsafe unsafeBitCast(
      dlsym(nil, "gettid"), to: (@convention(c) () -> pid_t).self)

    private func takeSIGUSR1OnThisThread() {
      var set = sigset_t()
      unsafe sigemptyset(&set)
      unsafe sigaddset(&set, SIGUSR1)
      unsafe pthread_sigmask(SIG_UNBLOCK, &set, nil)
    }

    /// Returns once the thread that `waiting` finds in a call of the system's has run the handler of a signal there. The signal goes to the
    /// process, and where another thread took it, it is sent again.
    private func cutShortByASignal(_ call: String, _ waiting: () -> pid_t?) async throws {
      // made here, as the first use of each makes it, which a handler may not
      threadThatTookTheSignal.store(numberOfThisThread(), ordering: .relaxed)
      var action = sigaction()
      unsafe action.__sigaction_handler.sa_handler = { _ in
        threadThatTookTheSignal.store(numberOfThisThread(), ordering: .relaxed)
      }
      // without SA_RESTART, so that the call is cut short
      try #require(unsafe sigaction(SIGUSR1, &action, nil) == 0)
      var isCutShort = false
      try await until(
        { isCutShort },
        after: {
          guard let thread = waiting() else { return }
          threadThatTookTheSignal.store(0, ordering: .relaxed)
          try #require(Foundation.kill(thread, SIGUSR1) == 0)
          var taker: pid_t = 0
          try await until(
            {
              taker = threadThatTookTheSignal.load(ordering: .relaxed)
              return taker != 0
            }, awaiting: "a thread of this process to take SIGUSR1")
          isCutShort = taker == thread
        }, awaiting: "SIGUSR1 to be taken by the thread that waits in \(call)")
    }

    /// The thread of this process that waits in a read of a pipe and takes SIGUSR1, or nil where none does.
    private func threadThatReadsAPipe() -> pid_t? {
      #if arch(x86_64)
        let readCall = "0"
      #else
        let readCall = "63"
      #endif
      return threadThatTakesSIGUSR1 { call in
        guard call.count > 1, call[0] == readCall,
          let descriptor = Int(call[1].dropFirst(2), radix: 16),
          let what = try? FileManager.default.destinationOfSymbolicLink(
            atPath: "/proc/self/fd/\(descriptor)")
        else { return false }
        return what.hasPrefix("pipe:")
      }
    }

    /// The thread of this process that waits in a `poll` and takes SIGUSR1, or nil where none does.
    private func threadThatPolls() -> pid_t? {
      #if arch(x86_64)
        let pollCall = "7"
      #else
        // ppoll, by which the C library polls there
        let pollCall = "73"
      #endif
      return threadThatTakesSIGUSR1 { call in call.first == Substring(pollCall) }
    }

    /// `isWanted` is given the number of the system call that a thread waits in, and its arguments.
    private func threadThatTakesSIGUSR1(in isWanted: @escaping ([Substring]) -> Bool) -> pid_t? {
      let threads = (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/task")) ?? []
      return threads.lazy.compactMap { thread -> pid_t? in
        guard
          let call = try? String(
            contentsOfFile: "/proc/self/task/\(thread)/syscall", encoding: .utf8),
          isWanted(call.split(separator: " ")),
          let status = try? String(
            contentsOfFile: "/proc/self/task/\(thread)/status", encoding: .utf8),
          let line = status.split(separator: "\n").first(where: { $0.hasPrefix("SigBlk:") }),
          let blocked = line.split(separator: "\t").last.flatMap({ UInt64($0, radix: 16) }),
          blocked & 1 << (SIGUSR1 - 1) == 0
        else { return nil }
        return pid_t(thread)
      }.first
    }
  #endif

  /// A pipe by which a test lets a program go on. This process has it open from before the program starts until `end()`, for reading too: the
  /// program's open for reading waits for nobody, and a line that is given before it stays. A program that waits for the line gets the end of
  /// the pipe in its place once the test is over or its process gone, however that ended, and so outlives neither.
  private struct GoAhead {
    /// For a program in perl that is given the path as its first argument: the pipe is open as `F` after it. The alarm is for a process of the
    /// test that is gone before the open, which would wait for good. A program that forks has this after the fork, as a child has no alarm of
    /// its parent's.
    static let opened = "alarm \(patienceInSeconds); open(F, '<', $ARGV[0]) or die"

    let path: String
    private let descriptor: Int32

    init(in folder: URL) throws {
      path = folder.appending(path: "go").path
      let made = unsafe mkfifo(path, 0o600)
      try #require(made == 0, "mkfifo(\(path)) ended with \(made), want 0")
      descriptor = unsafe open(path, O_RDWR | O_CLOEXEC)
      try #require(descriptor >= 0, "\(path) opened gave \(descriptor), want a descriptor")
    }

    func give() throws {
      let count = unsafe write(descriptor, "go\n", 3)
      try #require(count == 3, "write gave \(count), want 3")
    }

    /// Called in a `defer` right after `init`, before the program is started: the pipe is held until the test is over.
    func end() { close(descriptor) }
  }

  /// Shows whether a program that a test has killed still runs: it opens the pipe for writing, and its end closes it.
  private struct NamedPipe {
    let path: String
    private let reading: FileHandle

    init(in folder: URL) throws {
      path = folder.appending(path: "written-by-a-child").path
      let made = unsafe mkfifo(path, 0o600)
      try #require(made == 0, "mkfifo(\(path)) ended with \(made), want 0")
      let descriptor = unsafe open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
      try #require(
        descriptor >= 0, "\(path) opened for reading gave \(descriptor), want a descriptor")
      reading = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func untilAProgramWroteALine() async throws {
      var byte: UInt8 = 0
      try await until(
        { unsafe read(reading.fileDescriptor, &byte, 1) == 1 },
        awaiting: "an empty line written to \(path)")
    }

    func untilNoProgramWrites() async throws {
      var byte: UInt8 = 0
      try await until(
        // -1 while a program has it open for writing, as nothing is written
        { unsafe read(reading.fileDescriptor, &byte, 1) == 0 },
        awaiting: "the end of each program that has \(path) open for writing")
    }
  }
#endif
