import Foundation

extension Harness {
    public func connectMacCalendar(_ completion: @escaping (Error?) -> Void) {
        integrations.setMacCalendarEnabled(true)
        macCalendar.requestAccess(completion)
    }

    public func connectGoogleCalendar() -> Result<Void, HarnessFailure> {
        guard googleCalendar.isConfigured else { return .failure(HarnessFailure("Open Dictator → Plugins → Calendar → Connect.")) }
        if googleCalendar.isSignedIn { return .success(()) }
        let result = calendarSignIn.run(loginHint: gmail.credentials?.email) { self.notify(self.onGoogleChanged) }
        return result.map { _ in () }
    }

    public func disconnectGoogleCalendar() -> Result<Void, HarnessFailure> {
        calendarSignIn.cancel()
        let result = googleCalendar.signOut(preserving: gmail)
        notify(onGoogleChanged)
        return result
    }

    public func signInGmail() -> Result<GoogleCredentials, HarnessFailure> {
        journal.log("google", "opening the Google sign-in for Gmail in the browser")
        let result = gmailSignIn.run()
        if case let .failure(error) = result {
            journal.log("google", "gmail: \(error.message)")
        }
        notify(onGoogleChanged)
        return result
    }

    public func signInGmailInBackground() {
        guard !gmailSignIn.isRunning else {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = self?.signInGmail()
        }
    }

    public func cancelGmailSignIn() {
        gmailSignIn.cancel()
    }

    @discardableResult
    public func signOutGmail() -> Result<Void, HarnessFailure> {
        gmailSignIn.cancel()
        let result = gmail.signOut(preserving: googleCalendar)
        notify(onGoogleChanged)
        return result
    }
}
