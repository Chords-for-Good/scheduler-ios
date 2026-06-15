import SwiftUI
import Combine
import EventKit
import EventKitUI
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import MapKit

// MARK: - Models

struct AppUser: Identifiable, Equatable {
    let id: String
    var name: String
    var email: String
    var isAdmin: Bool
    var isMusician: Bool
    var instrument: String
    var isGroupLeader: Bool
    var isDisabled: Bool
}

struct GroupMember: Identifiable, Equatable {
    let id: String
    var name: String
    var instrument: String
}

struct MusicGroup: Identifiable, Equatable {
    let id: String
    var name: String
    var leaderId: String
    var leaderName: String
    var leaderProfileId: String?
    var memberIds: [String]
    var members: [GroupMember]
    var createdAt: Date
}

struct SeniorCenter: Identifiable, Equatable {
    let id: String
    var name: String
    var location: String
    var contactName: String
    var contactEmails: [String]
    var contactPhone: String
    var comments: String
    var maxMusicians: Int?
}

enum PerformanceStatus: String {
    case scheduled = "Scheduled"
    case canceled = "Canceled"
    case completed = "Completed"

    var firestoreValue: String {
        switch self {
        case .scheduled:
            return "scheduled"
        case .canceled:
            return "canceled"
        case .completed:
            return "completed"
        }
    }

    static func fromFirestoreValue(_ value: String) -> PerformanceStatus {
        switch value.lowercased() {
        case "canceled":
            return .canceled
        case "completed":
            return .completed
        default:
            return .scheduled
        }
    }
}

struct Performance: Identifiable, Equatable {
    let id: String
    var title: String
    var seniorCenterId: String
    var date: Date
    var durationMinutes: Int
    var maxMusicians: Int
    var notes: String
    var status: PerformanceStatus
    var cancellationReason: String?
    var completionUpdate: String
    var attendedMusicianIds: [String]
    var completedAt: Date?
    var completedBy: String?
    var completedByName: String?

    var isCanceled: Bool {
        status == .canceled
    }

    var isCompleted: Bool {
        status == .completed
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

enum ReservationStatus: String {
    case confirmed = "Confirmed"
    case waitlisted = "Waitlisted"
    case canceled = "Canceled"
    case notAttended = "Not Attended"

    var firestoreValue: String {
        switch self {
        case .confirmed:
            return "confirmed"
        case .waitlisted:
            return "waitlisted"
        case .canceled:
            return "canceled"
        case .notAttended:
            return "notAttended"
        }
    }

    static func fromFirestoreValue(_ value: String) -> ReservationStatus {
        switch value.lowercased() {
        case "waitlisted":
            return .waitlisted
        case "canceled":
            return .canceled
        case "notattended", "not_attended":
            return .notAttended
        default:
            return .confirmed
        }
    }
}

struct Reservation: Identifiable, Equatable {
    let id: String
    let userId: String
    let performanceId: String
    var status: ReservationStatus
    let reservedAt: Date
    var reservedByUserId: String
    var groupId: String?
    var groupName: String?
}

struct EventComment: Identifiable, Equatable {
    let id: String
    let performanceId: String
    let userId: String
    var comment: String
    var createdAt: Date
    var updatedAt: Date
}

// MARK: - Brand

enum Brand {
    static let background = Color(hex: 0xFBF2E5)
    static let surface = Color(hex: 0xFFF9EF)
    static let primary = Color(hex: 0x123857)
    static let primaryButton = Color(hex: 0x103756)
    static let gold = Color(hex: 0xD2A85F)
    static let red = Color(hex: 0xCD3F41)
    static let softGreen = Color(hex: 0xB1C5A4)
    static let secondaryText = Color(hex: 0x636363)
    static let muted = Color(hex: 0xA4A4A4)
}

extension Color {
    init(hex: Int, opacity: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

struct CalendarEventDraft: Identifiable {
    let id = UUID()
    let eventStore: EKEventStore
    let event: EKEvent
}

struct CalendarEventEditorView: UIViewControllerRepresentable {
    let draft: CalendarEventDraft
    let onComplete: (EKEventEditViewAction) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let controller = EKEventEditViewController()
        controller.eventStore = draft.eventStore
        controller.event = draft.event
        controller.editViewDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: EKEventEditViewController, context: Context) {
    }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let onComplete: (EKEventEditViewAction) -> Void

        init(onComplete: @escaping (EKEventEditViewAction) -> Void) {
            self.onComplete = onComplete
        }

        func eventEditViewController(
            _ controller: EKEventEditViewController,
            didCompleteWith action: EKEventEditViewAction
        ) {
            controller.dismiss(animated: true) {
                self.onComplete(action)
            }
        }
    }
}

// MARK: - App State

final class AppViewModel: ObservableObject {
    @Published var currentUser: AppUser?
    @Published var users: [AppUser] = []
    @Published var groups: [MusicGroup] = []
    @Published var seniorCenters: [SeniorCenter] = []
    @Published var performances: [Performance] = []
    @Published var reservations: [Reservation] = []
    @Published var eventComments: [EventComment] = []
    @Published var isLoadingAuthState = true
    @Published var userLoadError = ""
    @Published var groupLoadError = ""
    @Published var seniorCenterLoadError = ""
    @Published var performanceLoadError = ""

    private let db = Firestore.firestore()
    private let calendarEventStore = EKEventStore()
    private let userCreationAppName = "ChordsForGoodUserCreation"
    private var userListener: ListenerRegistration?
    private var groupListener: ListenerRegistration?
    private var seniorCenterListener: ListenerRegistration?
    private var performanceListener: ListenerRegistration?
    private var reservationListener: ListenerRegistration?
    private var commentListener: ListenerRegistration?

    init() {
        listenForAuthState()
    }

    deinit {
        userListener?.remove()
        groupListener?.remove()
        seniorCenterListener?.remove()
        performanceListener?.remove()
        reservationListener?.remove()
        commentListener?.remove()
    }

    var upcomingPerformances: [Performance] {
        performances
            .filter {
                $0.status == .scheduled &&
                $0.date >= Calendar.current.startOfDay(for: Date())
            }
            .sorted { $0.date < $1.date }
    }

    var publicUpcomingPerformances: [Performance] {
        Array(upcomingPerformances.prefix(5))
    }

    var managedPerformances: [Performance] {
        performances
            .sorted { $0.date < $1.date }
    }

    var managedCurrentPerformances: [Performance] {
        performances
            .filter { !isPastEvent($0) }
            .sorted { $0.date < $1.date }
    }

    var managedPastPerformances: [Performance] {
        performances
            .filter { isPastEvent($0) }
            .sorted { $0.date > $1.date }
    }

    var musicians: [AppUser] {
        users
            .filter { $0.isMusician && !$0.isDisabled }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var groupLeaders: [AppUser] {
        musicians.filter(\.isGroupLeader)
    }

    var sortedUsers: [AppUser] {
        users
            .sorted { first, second in
                if first.isDisabled != second.isDisabled {
                    return !first.isDisabled
                }

                if first.isAdmin != second.isAdmin {
                    return first.isAdmin
                }

                return first.name.localizedCaseInsensitiveCompare(second.name) == .orderedAscending
            }
    }

    private var activeAdminCount: Int {
        users.filter { $0.isAdmin && !$0.isDisabled }.count
    }

    func groupsForCurrentLeader() -> [MusicGroup] {
        guard let currentUser = currentUser else { return [] }
        var leaderIds = Set([currentUser.id])

        if let firebaseUserId = Auth.auth().currentUser?.uid {
            leaderIds.insert(firebaseUserId)
        }

        return groups
            .filter { group in
                leaderIds.contains(group.leaderId) || group.leaderProfileId == currentUser.id
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func groupsVisibleToCurrentUser() -> [MusicGroup] {
        return groups.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Firebase Authentication

    func listenForAuthState() {
        _ = Auth.auth().addStateDidChangeListener { [weak self] _, firebaseUser in
            guard let self = self else { return }

            if let firebaseUser = firebaseUser {
                self.loadUserProfile(userId: firebaseUser.uid) { result in
                    if case .failure = result {
                        self.logout()
                    }

                    self.isLoadingAuthState = false
                }
            } else {
                self.currentUser = nil
                self.users = []
                self.groups = []
                self.seniorCenters = []
                self.performances = []
                self.reservations = []
                self.eventComments = []
                self.userListener?.remove()
                self.userListener = nil
                self.groupListener?.remove()
                self.groupListener = nil
                self.seniorCenterListener?.remove()
                self.seniorCenterListener = nil
                self.performanceListener?.remove()
                self.performanceListener = nil
                self.reservationListener?.remove()
                self.reservationListener = nil
                self.commentListener?.remove()
                self.commentListener = nil
                self.listenForPublicInformation()
                self.isLoadingAuthState = false
            }
        }
    }

    func signIn(
        email: String,
        password: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Auth.auth().signIn(withEmail: email, password: password) { [weak self] result, error in
            guard let self = self else { return }

            if let error = error {
                completion(.failure(error))
                return
            }

            guard let userId = result?.user.uid else {
                completion(.failure(AppError.missingUserId))
                return
            }

            self.loadUserProfile(userId: userId) { result in
                switch result {
                case .success:
                    completion(.success(()))
                case .failure(let error):
                    self.logout()
                    completion(.failure(error))
                }
            }
        }
    }

    func updatePassword(
        currentPassword: String,
        newPassword: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let firebaseUser = Auth.auth().currentUser else {
            completion(.failure(AppError.missingUserId))
            return
        }

        guard let email = firebaseUser.email, !email.isEmpty else {
            completion(.failure(AppError.missingUserEmail))
            return
        }

        let credential = EmailAuthProvider.credential(withEmail: email, password: currentPassword)

        firebaseUser.reauthenticate(with: credential) { _, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            firebaseUser.updatePassword(to: newPassword) { error in
                if let error = error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    func logout() {
        do {
            try Auth.auth().signOut()
            currentUser = nil
            users = []
            groups = []
            seniorCenters = []
            performances = []
            reservations = []
            eventComments = []
            userListener?.remove()
            userListener = nil
            groupListener?.remove()
            groupListener = nil
            seniorCenterListener?.remove()
            seniorCenterListener = nil
            performanceListener?.remove()
            performanceListener = nil
            reservationListener?.remove()
            reservationListener = nil
            commentListener?.remove()
            commentListener = nil
            listenForPublicInformation()
        } catch {
            print("Logout error: \(error.localizedDescription)")
        }
    }

    private func listenForPublicInformation() {
        listenForSeniorCenters()
        listenForPerformances()
    }

    // MARK: Firestore User Profiles

    private func loadUserProfile(userId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        db.collection("users").document(userId).getDocument { [weak self] snapshot, error in
            guard let self = self else { return }

            if let error = error {
                completion(.failure(error))
                return
            }

            if let data = snapshot?.data() {
                self.finishLoadingUserProfile(userId: userId, data: data, completion: completion)
            } else {
                completion(.failure(AppError.missingUserProfile))
            }
        }
    }

    private func finishLoadingUserProfile(
        userId: String,
        data: [String: Any],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let appUser = appUser(id: userId, data: data)

        guard !appUser.isDisabled else {
            logout()
            completion(.failure(AppError.userDisabled))
            return
        }

        currentUser = appUser
        if appUser.isAdmin {
            listenForUsers()
        } else {
            listenForCurrentUser(userId: userId)
            users = [appUser]
            userLoadError = ""
        }
        listenForSeniorCenters()
        listenForGroups()
        listenForPerformances()
        listenForReservations()
        listenForComments()

        if !users.contains(where: { $0.id == appUser.id }) {
            users.append(appUser)
        }

        completion(.success(()))
    }

    private func listenForCurrentUser(userId: String) {
        userListener?.remove()
        userLoadError = ""

        userListener = db.collection("users").document(userId)
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    DispatchQueue.main.async {
                        self.userLoadError = error.localizedDescription
                    }
                    return
                }

                guard let data = snapshot?.data() else {
                    self.logout()
                    return
                }

                let refreshedUser = self.appUser(id: userId, data: data)

                DispatchQueue.main.async {
                    guard !refreshedUser.isDisabled else {
                        self.logout()
                        return
                    }

                    let shouldRefreshGroups =
                        self.currentUser?.isGroupLeader != refreshedUser.isGroupLeader ||
                        self.currentUser?.isAdmin != refreshedUser.isAdmin ||
                        self.currentUser?.isMusician != refreshedUser.isMusician
                    self.currentUser = refreshedUser
                    self.users = [refreshedUser]
                    self.userLoadError = ""

                    if refreshedUser.isAdmin {
                        self.listenForUsers()
                    }
                    self.listenForSeniorCenters()

                    if shouldRefreshGroups {
                        self.listenForGroups()
                    }
                }
            }
    }

    private func listenForUsers() {
        userListener?.remove()
        userLoadError = ""

        userListener = db.collection("users")
            .order(by: "name")
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    DispatchQueue.main.async {
                        self.userLoadError = error.localizedDescription
                    }
                    return
                }

                let loadedUserRecords: [(user: AppUser, isLinkedAuthProfile: Bool)] = snapshot?.documents.map { document in
                    let data = document.data()
                    let isLinkedAuthProfile =
                        (data["authUserId"] as? String) == document.documentID ||
                        data["linkedProfileId"] != nil

                    return (
                        user: self.appUser(id: document.documentID, data: data),
                        isLinkedAuthProfile: isLinkedAuthProfile
                    )
                } ?? []

                DispatchQueue.main.async {
                    let recordsByEmail = loadedUserRecords.reduce(
                        into: [String: (user: AppUser, isLinkedAuthProfile: Bool)]()
                    ) { result, record in
                        let emailKey = record.user.email
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased()
                        let key = emailKey.isEmpty ? record.user.id : emailKey

                        if let existing = result[key] {
                            if record.isLinkedAuthProfile && !existing.isLinkedAuthProfile {
                                result[key] = record
                            }
                        } else {
                            result[key] = record
                        }
                    }
                    let allLoadedUsers = loadedUserRecords.map { $0.user }
                    let loadedUsers = recordsByEmail.values.map { $0.user }

                    self.users = loadedUsers
                    self.userLoadError = ""

                    if let currentUser = self.currentUser {
                        let firebaseUserId = Auth.auth().currentUser?.uid
                        let refreshedCurrentUser = allLoadedUsers.first {
                            $0.id == currentUser.id || $0.id == firebaseUserId
                        }

                        guard let refreshedCurrentUser = refreshedCurrentUser else {
                            self.logout()
                            return
                        }

                        if refreshedCurrentUser.isDisabled {
                            self.logout()
                        } else {
                            let shouldRefreshGroups =
                                self.currentUser?.id != refreshedCurrentUser.id ||
                                self.currentUser?.isGroupLeader != refreshedCurrentUser.isGroupLeader ||
                                self.currentUser?.isAdmin != refreshedCurrentUser.isAdmin ||
                                self.currentUser?.isMusician != refreshedCurrentUser.isMusician
                            self.currentUser = refreshedCurrentUser

                            if !refreshedCurrentUser.isAdmin {
                                self.users = [refreshedCurrentUser]
                                self.listenForCurrentUser(userId: refreshedCurrentUser.id)
                            }
                            self.listenForSeniorCenters()

                            if shouldRefreshGroups {
                                self.listenForGroups()
                            }
                        }
                    }
                }
            }
    }

    private func appUser(from document: QueryDocumentSnapshot) -> AppUser {
        appUser(id: document.documentID, data: document.data())
    }

    private func appUser(id: String, data: [String: Any]) -> AppUser {
        return AppUser(
            id: id,
            name: data["name"] as? String ?? "Unknown User",
            email: data["email"] as? String ?? "",
            isAdmin: data["isAdmin"] as? Bool ?? false,
            isMusician: data["isMusician"] as? Bool ?? false,
            instrument: data["instrument"] as? String ?? "",
            isGroupLeader: data["isGroupLeader"] as? Bool ?? false,
            isDisabled: data["isDisabled"] as? Bool ?? false
        )
    }

    private func userCreationAuth() throws -> Auth {
        if let existingApp = FirebaseApp.app(name: userCreationAppName) {
            return Auth.auth(app: existingApp)
        }

        guard let defaultOptions = FirebaseApp.app()?.options else {
            throw AppError.missingFirebaseConfiguration
        }

        FirebaseApp.configure(name: userCreationAppName, options: defaultOptions)

        guard let userCreationApp = FirebaseApp.app(name: userCreationAppName) else {
            throw AppError.missingFirebaseConfiguration
        }

        return Auth.auth(app: userCreationApp)
    }

    func createUserProfile(
        name: String,
        email: String,
        temporaryPassword: String,
        isAdmin: Bool,
        isMusician: Bool,
        instrument: String,
        isGroupLeader: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstrument = instrument.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTemporaryPassword = temporaryPassword.trimmingCharacters(in: .whitespacesAndNewlines)

        guard cleanTemporaryPassword.count >= 6 else {
            completion(.failure(AppError.temporaryPasswordTooShort))
            return
        }

        guard isAdmin || isMusician else {
            completion(.failure(AppError.accountAccessRequired))
            return
        }

        guard !isGroupLeader || isMusician else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        guard !isMusician || !cleanInstrument.isEmpty else {
            completion(.failure(AppError.instrumentRequired))
            return
        }

        db.collection("users")
            .whereField("email", isEqualTo: cleanEmail)
            .limit(to: 1)
            .getDocuments { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    completion(.failure(error))
                    return
                }

                if snapshot?.documents.isEmpty == false {
                    completion(.failure(AppError.userProfileAlreadyExists))
                    return
                }

                let userCreationAuth: Auth
                do {
                    userCreationAuth = try self.userCreationAuth()
                } catch {
                    completion(.failure(error))
                    return
                }

                userCreationAuth.createUser(withEmail: cleanEmail, password: cleanTemporaryPassword) { [weak self] result, error in
                    guard let self = self else { return }

                    if let error = error {
                        try? userCreationAuth.signOut()
                        completion(.failure(error))
                        return
                    }

                    guard let createdFirebaseUser = result?.user else {
                        try? userCreationAuth.signOut()
                        completion(.failure(AppError.missingUserId))
                        return
                    }

                    let newUserId = createdFirebaseUser.uid
                    let profileData: [String: Any] = [
                        "authUserId": newUserId,
                        "name": cleanName,
                        "email": cleanEmail,
                        "isAdmin": isAdmin,
                        "isMusician": isMusician,
                        "instrument": cleanInstrument,
                        "isGroupLeader": isGroupLeader,
                        "isDisabled": false,
                        "createdAt": Timestamp(date: Date()),
                        "createdBy": self.currentUser?.id ?? "",
                        "updatedAt": Timestamp(date: Date())
                    ]

                    self.db.collection("users").document(newUserId).setData(profileData) { error in
                        if let error = error {
                            createdFirebaseUser.delete { _ in
                                try? userCreationAuth.signOut()
                                completion(.failure(error))
                            }
                        } else {
                            try? userCreationAuth.signOut()
                            completion(.success(()))
                        }
                    }
                }
            }
    }

    func updateUserAccess(
        user: AppUser,
        isAdmin: Bool,
        isMusician: Bool,
        instrument: String,
        isGroupLeader: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        if user.isAdmin, !user.isDisabled, !isAdmin, activeAdminCount <= 1 {
            completion(.failure(AppError.lastAdminRequired))
            return
        }

        guard isAdmin || isMusician else {
            completion(.failure(AppError.accountAccessRequired))
            return
        }

        guard !isGroupLeader || isMusician else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        let cleanInstrument = instrument.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !isMusician || !cleanInstrument.isEmpty else {
            completion(.failure(AppError.instrumentRequired))
            return
        }

        db.collection("users").document(user.id).updateData([
            "isAdmin": isAdmin,
            "isMusician": isMusician,
            "instrument": cleanInstrument,
            "isGroupLeader": isGroupLeader,
            "updatedBy": currentUser?.id ?? "",
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func updateCurrentUserParticipation(
        isMusician: Bool,
        isGroupLeader: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isAdmin else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard !isGroupLeader || isMusician else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        db.collection("users").document(currentUser.id).updateData([
            "isMusician": isMusician,
            "isGroupLeader": isGroupLeader,
            "updatedBy": currentUser.id,
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func setUserDisabled(
        user: AppUser,
        isDisabled: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        if user.isAdmin, !user.isDisabled, isDisabled, activeAdminCount <= 1 {
            completion(.failure(AppError.lastAdminRequired))
            return
        }

        guard isDisabled else {
            db.collection("users").document(user.id).updateData([
                "isDisabled": false,
                "updatedBy": currentUser?.id ?? "",
                "updatedAt": Timestamp(date: Date())
            ]) { error in
                if let error = error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
            return
        }

        removeUserFromGroupsAndReservations(user: user, deleteProfile: false, completion: completion)
    }

    func deleteUserProfile(
        user: AppUser,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        if user.isAdmin, !user.isDisabled, activeAdminCount <= 1 {
            completion(.failure(AppError.lastAdminRequired))
            return
        }

        removeUserFromGroupsAndReservations(user: user, deleteProfile: true, completion: completion)
    }

    private func removeUserFromGroupsAndReservations(
        user: AppUser,
        deleteProfile: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let group = DispatchGroup()
        var loadedGroupDocuments: [QueryDocumentSnapshot] = []
        var loadedReservationDocuments: [QueryDocumentSnapshot] = []
        var readError: Error?

        group.enter()
        db.collection("groups").getDocuments { snapshot, error in
            if let error {
                readError = error
            } else {
                loadedGroupDocuments = snapshot?.documents ?? []
            }
            group.leave()
        }

        group.enter()
        db.collection("reservations").getDocuments { snapshot, error in
            if let error {
                readError = error
            } else {
                loadedReservationDocuments = snapshot?.documents ?? []
            }
            group.leave()
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }

            if let readError {
                completion(.failure(readError))
                return
            }

            let batch = self.db.batch()
            let now = Timestamp(date: Date())
            let ledGroupIds = Set(
                loadedGroupDocuments.compactMap { document in
                    document.data()["leaderId"] as? String == user.id ? document.documentID : nil
                }
            )

            for document in loadedGroupDocuments {
                let data = document.data()
                let memberIds = data["memberIds"] as? [String] ?? []

                guard memberIds.contains(user.id) || ledGroupIds.contains(document.documentID) else {
                    continue
                }

                if ledGroupIds.contains(document.documentID) {
                    batch.deleteDocument(document.reference)
                    continue
                }

                let members = (data["members"] as? [[String: Any]] ?? []).filter {
                    ($0["id"] as? String) != user.id
                }

                batch.updateData([
                    "memberIds": memberIds.filter { $0 != user.id },
                    "members": members,
                    "updatedAt": now,
                    "updatedBy": self.currentUser?.id ?? ""
                ], forDocument: document.reference)
            }

            for document in loadedReservationDocuments {
                let data = document.data()
                let status = data["status"] as? String ?? ReservationStatus.confirmed.firestoreValue
                let userId = data["userId"] as? String
                let groupId = data["groupId"] as? String
                let shouldCancel = userId == user.id || (groupId.map { ledGroupIds.contains($0) } ?? false)

                guard shouldCancel, status != ReservationStatus.canceled.firestoreValue else {
                    continue
                }

                batch.updateData([
                    "status": ReservationStatus.canceled.firestoreValue,
                    "canceledAt": now,
                    "canceledBy": self.currentUser?.id ?? "",
                    "updatedAt": now
                ], forDocument: document.reference)
            }

            let userDocument = self.db.collection("users").document(user.id)
            if deleteProfile {
                batch.deleteDocument(userDocument)
            } else {
                batch.updateData([
                    "isDisabled": true,
                    "isGroupLeader": false,
                    "updatedBy": self.currentUser?.id ?? "",
                    "updatedAt": now
                ], forDocument: userDocument)
            }

            batch.commit { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    // MARK: Firestore Groups

    private func listenForGroups() {
        groupListener?.remove()
        groupLoadError = ""

        guard let currentUser = currentUser else {
            groups = []
            return
        }

        let query: Query
        if currentUser.isAdmin {
            query = db.collection("groups")
        } else if currentUser.isMusician {
            query = db.collection("groups").whereField("memberIds", arrayContains: currentUser.id)
        } else {
            groups = []
            return
        }

        groupListener = query.addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    DispatchQueue.main.async {
                        self.groupLoadError = error.localizedDescription
                    }
                    return
                }

                let loadedGroups = snapshot?.documents.compactMap { document in
                    self.musicGroup(from: document)
                } ?? []
                let sortedGroups = loadedGroups.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }

                DispatchQueue.main.async {
                    self.groups = sortedGroups
                    self.groupLoadError = ""
                }
            }
    }

    private func musicGroup(from document: QueryDocumentSnapshot) -> MusicGroup? {
        let data = document.data()

        guard
            let name = data["name"] as? String,
            let leaderId = data["leaderId"] as? String
        else {
            return nil
        }

        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue() ?? Date()
        let members = (data["members"] as? [[String: Any]] ?? []).compactMap { memberData -> GroupMember? in
            guard let id = memberData["id"] as? String, let name = memberData["name"] as? String else {
                return nil
            }

            return GroupMember(
                id: id,
                name: name,
                instrument: memberData["instrument"] as? String ?? ""
            )
        }

        return MusicGroup(
            id: document.documentID,
            name: name,
            leaderId: leaderId,
            leaderName: data["leaderName"] as? String ?? "Group Leader",
            leaderProfileId: data["leaderProfileId"] as? String,
            memberIds: data["memberIds"] as? [String] ?? [],
            members: members,
            createdAt: createdAt
        )
    }

    func createGroup(
        name: String,
        leader: AppUser,
        memberIds: [String],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard leader.isMusician, leader.isGroupLeader else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        guard !memberIds.isEmpty else {
            completion(.failure(AppError.groupMembersRequired))
            return
        }

        let selectedMembers = musicians
            .filter { memberIds.contains($0.id) }
            .map { [
                "id": $0.id,
                "name": $0.name,
                "instrument": $0.instrument
            ] }

        let document = db.collection("groups").document()
        document.setData([
            "name": name,
            "leaderId": leader.id,
            "leaderName": leader.name,
            "leaderProfileId": leader.id,
            "memberIds": memberIds,
            "members": selectedMembers,
            "createdAt": Timestamp(date: Date()),
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func updateGroup(
        group: MusicGroup,
        name: String,
        leader: AppUser,
        memberIds: [String],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard leader.isMusician, leader.isGroupLeader else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        guard !memberIds.isEmpty else {
            completion(.failure(AppError.groupMembersRequired))
            return
        }

        let newMemberIds = Set(memberIds)
        let oldMemberIds = Set(group.memberIds)
        let addedMemberIds = newMemberIds.subtracting(oldMemberIds)
        let removedMemberIds = oldMemberIds.subtracting(newMemberIds)
        let selectedMembers = musicians
            .filter { newMemberIds.contains($0.id) }
            .map { [
                "id": $0.id,
                "name": $0.name,
                "instrument": $0.instrument
            ] }
        let updatedGroup = MusicGroup(
            id: group.id,
            name: name,
            leaderId: leader.id,
            leaderName: leader.name,
            leaderProfileId: leader.id,
            memberIds: memberIds,
            members: selectedMembers.compactMap { data in
                guard let id = data["id"], let name = data["name"] else { return nil }
                return GroupMember(id: id, name: name, instrument: data["instrument"] ?? "")
            },
            createdAt: group.createdAt
        )
        let batch = db.batch()
        let now = Timestamp(date: Date())

        batch.updateData([
            "name": name,
            "leaderId": leader.id,
            "leaderName": leader.name,
            "leaderProfileId": leader.id,
            "memberIds": memberIds,
            "members": selectedMembers,
            "updatedAt": now,
            "updatedBy": currentUser?.id ?? ""
        ], forDocument: db.collection("groups").document(group.id))

        let activeGroupReservations = reservations.filter {
            $0.groupId == group.id && $0.status != .canceled
        }
        let affectedPerformanceIds = Set(activeGroupReservations.map(\.performanceId))

        for performanceId in affectedPerformanceIds {
            guard let performance = performances.first(where: { $0.id == performanceId }) else {
                continue
            }

            let groupReservations = activeGroupReservations.filter { $0.performanceId == performanceId }
            let removedReservations = groupReservations.filter { removedMemberIds.contains($0.userId) }

            for reservation in groupReservations where !removedMemberIds.contains(reservation.userId) {
                batch.updateData([
                    "groupName": name,
                    "reservedByUserId": leader.id,
                    "updatedAt": now
                ], forDocument: db.collection("reservations").document(reservation.id))
            }

            for reservation in removedReservations {
                batch.updateData([
                    "status": ReservationStatus.canceled.firestoreValue,
                    "canceledAt": now,
                    "canceledBy": currentUser?.id ?? "",
                    "updatedAt": now
                ], forDocument: db.collection("reservations").document(reservation.id))
            }

            guard performance.status == .scheduled else {
                continue
            }

            let removedConfirmedCount = removedReservations.filter { $0.status == .confirmed }.count
            let confirmedCountAfterRemovals = confirmedReservations(for: performance).count - removedConfirmedCount
            let availableSpots = max(0, performance.maxMusicians - confirmedCountAfterRemovals)
            let activeUserIdsAfterRemovals = Set(
                reservations
                    .filter {
                        $0.performanceId == performanceId &&
                        $0.status != .canceled &&
                        !removedMemberIds.contains($0.userId)
                    }
                    .map(\.userId)
            )
            let membersToAdd = memberIds.filter {
                addedMemberIds.contains($0) && !activeUserIdsAfterRemovals.contains($0)
            }

            for memberId in membersToAdd.prefix(availableSpots) {
                let document = db.collection("reservations")
                    .document(reservationDocumentId(performanceId: performanceId, userId: memberId))
                let data = reservationData(
                    performance: performance,
                    userId: memberId,
                    status: .confirmed,
                    reservedByUserId: leader.id,
                    group: updatedGroup
                )
                batch.setData(data, forDocument: document, merge: true)
            }
        }

        batch.commit { error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    // MARK: Firestore Senior Centers

    private func listenForSeniorCenters() {
        seniorCenterListener?.remove()
        seniorCenterLoadError = ""

        seniorCenterListener = db.collection("seniorCenters")
            .order(by: "name")
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    DispatchQueue.main.async {
                        self.seniorCenterLoadError = error.localizedDescription
                    }
                    return
                }

                let loadedCenters = snapshot?.documents.map { document in
                    self.seniorCenter(from: document)
                } ?? []

                DispatchQueue.main.async {
                    self.seniorCenters = loadedCenters
                    self.seniorCenterLoadError = ""
                }
            }
    }

    private func seniorCenter(from document: QueryDocumentSnapshot) -> SeniorCenter {
        let data = document.data()

        return SeniorCenter(
            id: document.documentID,
            name: data["name"] as? String ?? "",
            location: data["location"] as? String ?? "",
            contactName: data["contactName"] as? String ?? "",
            contactEmails: data["contactEmails"] as? [String] ?? [],
            contactPhone: data["contactPhone"] as? String ?? "",
            comments: data["comments"] as? String ?? "",
            maxMusicians: optionalIntValue(data["maxMusicians"])
        )
    }

    private func optionalIntValue(_ value: Any?) -> Int? {
        if let intValue = value as? Int {
            return intValue
        }

        if let number = value as? NSNumber {
            return number.intValue
        }

        return nil
    }

    func createSeniorCenter(
        name: String,
        location: String,
        contactName: String,
        contactEmails: [String],
        contactPhone: String,
        comments: String,
        maxMusicians: Int?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        let document = db.collection("seniorCenters").document()
        document.setData(seniorCenterData(
            name: name,
            location: location,
            contactName: contactName,
            contactEmails: contactEmails,
            contactPhone: contactPhone,
            comments: comments,
            maxMusicians: maxMusicians,
            isNew: true
        )) { error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func updateSeniorCenter(
        id: String,
        name: String,
        location: String,
        contactName: String,
        contactEmails: [String],
        contactPhone: String,
        comments: String,
        maxMusicians: Int?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        db.collection("seniorCenters").document(id).updateData(seniorCenterData(
            name: name,
            location: location,
            contactName: contactName,
            contactEmails: contactEmails,
            contactPhone: contactPhone,
            comments: comments,
            maxMusicians: maxMusicians,
            isNew: false
        )) { error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func deleteSeniorCenter(_ center: SeniorCenter, completion: @escaping (Result<Void, Error>) -> Void) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        db.collection("seniorCenters").document(center.id).delete { error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    private func seniorCenterData(
        name: String,
        location: String,
        contactName: String,
        contactEmails: [String],
        contactPhone: String,
        comments: String,
        maxMusicians: Int?,
        isNew: Bool
    ) -> [String: Any] {
        var data: [String: Any] = [
            "name": name,
            "location": location,
            "contactName": contactName,
            "contactEmails": contactEmails,
            "contactPhone": contactPhone,
            "comments": comments,
            "maxMusicians": (maxMusicians as Any?) ?? NSNull(),
            "updatedAt": Timestamp(date: Date()),
            "updatedBy": currentUser?.id ?? ""
        ]

        if isNew {
            data["createdAt"] = Timestamp(date: Date())
            data["createdBy"] = currentUser?.id ?? ""
        }

        return data
    }

    // MARK: Firestore Performances

    private func listenForPerformances() {
        performanceListener?.remove()
        performanceLoadError = ""

        var query: Query = db.collection("performances")
            .order(by: "date")

        if currentUser == nil {
            query = db.collection("performances")
                .whereField("status", isEqualTo: PerformanceStatus.scheduled.firestoreValue)
                .whereField("date", isGreaterThanOrEqualTo: Timestamp(date: Calendar.current.startOfDay(for: Date())))
                .order(by: "date")
                .limit(to: 5)
        }

        performanceListener = query
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    DispatchQueue.main.async {
                        if self.currentUser == nil {
                            self.performanceLoadError = ""
                        } else {
                            self.performanceLoadError = error.localizedDescription
                        }
                    }
                    return
                }

                let loadedPerformances = snapshot?.documents.compactMap { document in
                    self.performance(from: document)
                } ?? []

                DispatchQueue.main.async {
                    self.performances = loadedPerformances
                    self.performanceLoadError = ""
                }
            }
    }

    private func performance(from document: QueryDocumentSnapshot) -> Performance? {
        let data = document.data()

        guard
            let title = data["title"] as? String,
            let seniorCenterId = data["seniorCenterId"] as? String
        else {
            return nil
        }

        let timestamp = data["date"] as? Timestamp
        let date = timestamp?.dateValue() ?? Date()
        let statusString = data["status"] as? String ?? PerformanceStatus.scheduled.firestoreValue

        return Performance(
            id: document.documentID,
            title: title,
            seniorCenterId: seniorCenterId,
            date: date,
            durationMinutes: intValue(data["durationMinutes"], defaultValue: 60),
            maxMusicians: intValue(data["maxMusicians"], defaultValue: 4),
            notes: data["notes"] as? String ?? "",
            status: PerformanceStatus.fromFirestoreValue(statusString),
            cancellationReason: data["cancellationReason"] as? String,
            completionUpdate: data["completionUpdate"] as? String ?? "",
            attendedMusicianIds: data["attendedMusicianIds"] as? [String] ?? [],
            completedAt: (data["completedAt"] as? Timestamp)?.dateValue(),
            completedBy: data["completedBy"] as? String,
            completedByName: data["completedByName"] as? String
        )
    }

    private func intValue(_ value: Any?, defaultValue: Int) -> Int {
        if let intValue = value as? Int {
            return intValue
        }

        if let number = value as? NSNumber {
            return number.intValue
        }

        return defaultValue
    }

    func createPerformance(
        title: String,
        seniorCenter: SeniorCenter,
        date: Date,
        durationMinutes: Int,
        maxMusicians: Int,
        notes: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        let document = db.collection("performances").document()
        document.setData([
            "title": title,
            "seniorCenterId": seniorCenter.id,
            "date": Timestamp(date: date),
            "durationMinutes": durationMinutes,
            "maxMusicians": maxMusicians,
            "notes": notes,
            "status": PerformanceStatus.scheduled.firestoreValue,
            "cancellationReason": NSNull(),
            "completionLeaderIds": [],
            "createdAt": Timestamp(date: Date()),
            "createdBy": currentUser?.id ?? "",
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func updatePerformance(
        performanceId: String,
        title: String,
        date: Date,
        durationMinutes: Int,
        maxMusicians: Int,
        notes: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        db.collection("performances").document(performanceId).updateData([
            "title": title,
            "date": Timestamp(date: date),
            "durationMinutes": durationMinutes,
            "maxMusicians": maxMusicians,
            "notes": notes,
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func cancelPerformance(
        performanceId: String,
        reason: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        db.collection("performances").document(performanceId).updateData([
            "status": PerformanceStatus.canceled.firestoreValue,
            "cancellationReason": reason,
            "canceledAt": Timestamp(date: Date()),
            "canceledBy": currentUser?.id ?? "",
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func completePerformance(
        _ performance: Performance,
        update: String,
        attendedMusicianIds: [String],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser else {
            completion(.failure(AppError.missingUserProfile))
            return
        }

        guard currentUser.isAdmin || canCurrentGroupLeaderComplete(performance) else {
            completion(.failure(AppError.adminOrGroupLeaderRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceAlreadyFinalized))
            return
        }

        guard isPastEvent(performance) else {
            completion(.failure(AppError.eventNotStarted))
            return
        }

        let cleanUpdate = update.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanUpdate.isEmpty else {
            completion(.failure(AppError.emptyCompletionUpdate))
            return
        }

        let attendedIds = Set(attendedMusicianIds)
        let completionReservations = completionEligibleReservations(for: performance)
        let batch = db.batch()
        let performanceDocument = db.collection("performances").document(performance.id)

        batch.updateData([
            "status": PerformanceStatus.completed.firestoreValue,
            "completionUpdate": cleanUpdate,
            "attendedMusicianIds": attendedMusicianIds,
            "completedAt": Timestamp(date: Date()),
            "completedBy": currentUser.id,
            "completedByName": currentUser.name,
            "updatedAt": Timestamp(date: Date())
        ], forDocument: performanceDocument)

        for reservation in completionReservations {
            let reservationDocument = db.collection("reservations").document(reservation.id)
            let didAttend = attendedIds.contains(reservation.userId)

            batch.updateData([
                "status": didAttend ? ReservationStatus.confirmed.firestoreValue : ReservationStatus.notAttended.firestoreValue,
                "attended": didAttend,
                "attendanceUpdatedAt": Timestamp(date: Date()),
                "attendanceUpdatedBy": currentUser.id,
                "updatedAt": Timestamp(date: Date())
            ], forDocument: reservationDocument)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func deletePerformance(
        performanceId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard let performance = performances.first(where: { $0.id == performanceId }),
              !isPastEvent(performance) else {
            completion(.failure(AppError.pastEventCannotBeDeleted))
            return
        }

        db.collection("reservations")
            .whereField("performanceId", isEqualTo: performanceId)
            .getDocuments { [weak self] snapshot, error in
                guard let self = self else { return }

                if let error = error {
                    completion(.failure(error))
                    return
                }

                let reservationDocuments = snapshot?.documents ?? []
                let hasActiveReservations = reservationDocuments.contains { document in
                    let status = document.data()["status"] as? String ?? ReservationStatus.confirmed.firestoreValue
                    return status != ReservationStatus.canceled.firestoreValue
                }

                guard !hasActiveReservations else {
                    completion(.failure(AppError.eventHasReservations))
                    return
                }

                let batch = self.db.batch()

                for document in reservationDocuments {
                    batch.deleteDocument(document.reference)
                }

                batch.deleteDocument(self.db.collection("performances").document(performanceId))

                batch.commit { error in
                    if let error = error {
                        completion(.failure(error))
                    } else {
                        completion(.success(()))
                    }
                }
            }
    }

    func deleteFinalizedPerformanceForTesting(
        performanceId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard let performance = performances.first(where: { $0.id == performanceId }),
              performance.isCompleted || performance.isCanceled else {
            completion(.failure(AppError.performanceAlreadyFinalized))
            return
        }

        let dispatchGroup = DispatchGroup()
        var loadedReservationDocuments: [QueryDocumentSnapshot] = []
        var loadedCommentDocuments: [QueryDocumentSnapshot] = []
        var loadError: Error?

        dispatchGroup.enter()
        db.collection("reservations")
            .whereField("performanceId", isEqualTo: performanceId)
            .getDocuments { snapshot, error in
                if let error {
                    loadError = error
                } else {
                    loadedReservationDocuments = snapshot?.documents ?? []
                }
                dispatchGroup.leave()
            }

        dispatchGroup.enter()
        db.collection("eventComments")
            .whereField("performanceId", isEqualTo: performanceId)
            .getDocuments { snapshot, error in
                if let error {
                    loadError = error
                } else {
                    loadedCommentDocuments = snapshot?.documents ?? []
                }
                dispatchGroup.leave()
            }

        dispatchGroup.notify(queue: .main) { [weak self] in
            guard let self = self else { return }

            if let loadError {
                completion(.failure(loadError))
                return
            }

            let batch = self.db.batch()

            for document in loadedReservationDocuments {
                batch.deleteDocument(document.reference)
            }

            for document in loadedCommentDocuments {
                batch.deleteDocument(document.reference)
            }

            batch.deleteDocument(self.db.collection("performances").document(performanceId))

            batch.commit { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    func createCalendarEventDraft(
        for performance: Performance,
        completion: @escaping (Result<CalendarEventDraft, Error>) -> Void
    ) {
        requestCalendarAccess { [weak self] result in
            guard let self = self else { return }

            switch result {
            case .success:
                let event = EKEvent(eventStore: self.calendarEventStore)
                let seniorCenterName = self.seniorCenterName(for: performance)
                let location = self.seniorCenterLocation(for: performance)
                event.title = performance.title
                event.startDate = performance.date
                event.endDate = performance.date.addingTimeInterval(TimeInterval(performance.durationMinutes * 60))
                event.location = location
                event.notes = self.calendarNotes(
                    for: performance,
                    seniorCenterName: seniorCenterName,
                    location: location
                )

                guard let calendar = self.preferredCalendar() else {
                    completion(.failure(AppError.noWritableCalendar))
                    return
                }

                event.calendar = calendar
                completion(.success(CalendarEventDraft(eventStore: self.calendarEventStore, event: event)))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func requestCalendarAccess(completion: @escaping (Result<Void, Error>) -> Void) {
        let status = EKEventStore.authorizationStatus(for: .event)

        switch status {
        case .fullAccess, .writeOnly:
            completion(.success(()))
        case .notDetermined:
            if #available(iOS 17.0, *) {
                calendarEventStore.requestFullAccessToEvents { granted, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            completion(.failure(error))
                        } else if granted {
                            completion(.success(()))
                        } else {
                            completion(.failure(AppError.calendarAccessDenied))
                        }
                    }
                }
            } else {
                calendarEventStore.requestAccess(to: .event) { granted, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            completion(.failure(error))
                        } else if granted {
                            completion(.success(()))
                        } else {
                            completion(.failure(AppError.calendarAccessDenied))
                        }
                    }
                }
            }
        case .denied, .restricted:
            completion(.failure(AppError.calendarAccessDenied))
        @unknown default:
            completion(.failure(AppError.calendarAccessDenied))
        }
    }

    private func preferredCalendar() -> EKCalendar? {
        let writableCalendars = calendarEventStore
            .calendars(for: .event)
            .filter(\.allowsContentModifications)

        if let zohoCalendar = writableCalendars.first(where: { calendar in
            let calendarTitle = calendar.title.lowercased()
            let sourceTitle = calendar.source.title.lowercased()
            return calendarTitle.contains("zoho") || sourceTitle.contains("zoho")
        }) {
            return zohoCalendar
        }

        if let defaultCalendar = calendarEventStore.defaultCalendarForNewEvents,
           defaultCalendar.allowsContentModifications {
            return defaultCalendar
        }

        return writableCalendars.first
    }

    private func calendarNotes(
        for performance: Performance,
        seniorCenterName: String,
        location: String
    ) -> String {
        [
            "Chords for Good event",
            "Senior Center: \(seniorCenterName)",
            "Location: \(location)",
            "Max Musicians: \(performance.maxMusicians)",
            performance.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "Notes: \(performance.notes)",
            "Event ID: \(performance.id)"
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    func reminderEmailURL(for performance: Performance) throws -> URL {
        guard currentUser?.isAdmin == true else {
            throw AppError.adminRequired
        }

        guard performance.status == .scheduled, !isPastEvent(performance) else {
            throw AppError.reminderUnavailable
        }

        guard let seniorCenter = seniorCenter(for: performance) else {
            throw AppError.missingSeniorCenter
        }

        let contactEmails = cleanContactEmails(for: seniorCenter)

        guard !contactEmails.isEmpty else {
            throw AppError.missingSeniorCenterEmail
        }

        guard let currentUser = currentUser,
              !currentUser.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.missingUserEmail
        }

        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmails.joined(separator: ",")
        components.queryItems = [
            URLQueryItem(name: "cc", value: currentUser.email),
            URLQueryItem(name: "subject", value: reminderEmailSubject(for: performance)),
            URLQueryItem(name: "body", value: reminderEmailBody(for: performance, seniorCenter: seniorCenter))
        ]

        guard let url = components.url else {
            throw AppError.emailComposeUnavailable
        }

        return url
    }

    func performanceRequestEmailURL(for seniorCenter: SeniorCenter) throws -> URL {
        guard currentUser?.isAdmin == true else {
            throw AppError.adminRequired
        }

        let contactEmails = cleanContactEmails(for: seniorCenter)

        guard !contactEmails.isEmpty else {
            throw AppError.missingSeniorCenterEmail
        }

        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmails.joined(separator: ",")
        components.queryItems = [
            URLQueryItem(name: "subject", value: performanceRequestEmailSubject(for: seniorCenter)),
            URLQueryItem(name: "body", value: performanceRequestEmailBody(for: seniorCenter))
        ]

        guard let url = components.url else {
            throw AppError.emailComposeUnavailable
        }

        return url
    }

    private func cleanContactEmails(for seniorCenter: SeniorCenter) -> [String] {
        seniorCenter.contactEmails
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func reminderEmailSubject(for performance: Performance) -> String {
        "Chords for Good upcoming performance reminder"
    }

    private func reminderEmailBody(for performance: Performance, seniorCenter: SeniorCenter) -> String {
        let groupLines = groupReminderLines(for: performance)
        let activeReservationCount = activeReservations(for: performance).count
        let notes = performance.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let greeting = emailGreeting(for: seniorCenter)

        var lines = [
            greeting,
            "",
            "This is a reminder for the upcoming Chords for Good event.",
            "",
            "Date and time: \(performance.formattedDate)",
            "Senior center: \(seniorCenter.name)",
            "Location: \(seniorCenter.location)",
            "Musicians signed up: \(activeReservationCount)"
        ]

        if !notes.isEmpty {
            lines.append("Notes: \(notes)")
        }

        if !groupLines.isEmpty {
            lines.append("")
            lines.append(contentsOf: groupLines)
        }

        lines.append(contentsOf: [
            "",
            "Thank you,",
            "Chords for Good"
        ])

        return lines.joined(separator: "\n")
    }

    private func performanceRequestEmailSubject(for seniorCenter: SeniorCenter) -> String {
        "Chords for Good performance request"
    }

    private func performanceRequestEmailBody(for seniorCenter: SeniorCenter) -> String {
        [
            emailGreeting(for: seniorCenter),
            "",
            "I am reaching out from Chords for Good to see if \(seniorCenter.name) would be interested in scheduling a music performance for your residents.",
            "",
            "Please let us know what dates and times may work for your center.",
            "",
            "Location: \(seniorCenter.location)",
            "",
            "Thank you,",
            "Chords for Good"
        ]
        .joined(separator: "\n")
    }

    private func emailGreeting(for seniorCenter: SeniorCenter) -> String {
        let contactName = seniorCenter.contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        return contactName.isEmpty ? "Hello," : "Hello \(contactName),"
    }

    private func groupReminderLines(for performance: Performance) -> [String] {
        let groupReservations = activeReservations(for: performance)
            .filter { $0.groupId != nil }

        var lines: [String] = []
        var seenGroupIds = Set<String>()

        for reservation in groupReservations {
            guard let groupId = reservation.groupId, !seenGroupIds.contains(groupId) else {
                continue
            }

            seenGroupIds.insert(groupId)
            let group = groups.first { $0.id == groupId }
            let groupName = group?.name ?? reservation.groupName ?? "Unknown Group"
            let leaderName = group?.leaderName ?? musicianName(for: reservation.reservedByUserId)
            lines.append("Group: \(groupName), Leader: \(leaderName)")
        }

        return lines
    }

    // MARK: Firestore Reservations

    private func listenForReservations() {
        reservationListener?.remove()

        reservationListener = db.collection("reservations")
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if error != nil {
                    return
                }

                let loadedReservations = snapshot?.documents.compactMap { document in
                    self.reservation(from: document)
                } ?? []

                DispatchQueue.main.async {
                    self.reservations = loadedReservations
                }
            }
    }

    private func reservation(from document: QueryDocumentSnapshot) -> Reservation? {
        let data = document.data()

        guard
            let userId = data["userId"] as? String,
            let performanceId = data["performanceId"] as? String
        else {
            return nil
        }

        let statusString = data["status"] as? String ?? ReservationStatus.confirmed.firestoreValue
        let reservedAt = (data["reservedAt"] as? Timestamp)?.dateValue() ?? Date()

        return Reservation(
            id: document.documentID,
            userId: userId,
            performanceId: performanceId,
            status: ReservationStatus.fromFirestoreValue(statusString),
            reservedAt: reservedAt,
            reservedByUserId: data["reservedByUserId"] as? String ?? userId,
            groupId: data["groupId"] as? String,
            groupName: data["groupName"] as? String
        )
    }

    private func reservationDocumentId(performanceId: String, userId: String) -> String {
        "\(performanceId)_\(userId)"
    }

    private func leaderId(for group: MusicGroup) -> String {
        group.leaderProfileId ?? group.leaderId
    }

    private func completionLeaderIds(
        for performance: Performance,
        excludingGroupIds: Set<String> = [],
        addingGroup: MusicGroup? = nil
    ) -> [String] {
        var leaderIds = Set<String>()

        for reservation in activeReservations(for: performance) {
            guard let groupId = reservation.groupId, !excludingGroupIds.contains(groupId) else {
                continue
            }

            if let group = groups.first(where: { $0.id == groupId }) {
                leaderIds.insert(leaderId(for: group))
            } else {
                leaderIds.insert(reservation.reservedByUserId)
            }
        }

        if let addingGroup {
            leaderIds.insert(leaderId(for: addingGroup))
        }

        return leaderIds.sorted()
    }

    private func reservationData(
        performance: Performance,
        userId: String,
        status: ReservationStatus,
        reservedByUserId: String,
        group: MusicGroup?
    ) -> [String: Any] {
        [
            "userId": userId,
            "performanceId": performance.id,
            "status": status.firestoreValue,
            "reservedAt": Timestamp(date: Date()),
            "reservedByUserId": reservedByUserId,
            "groupId": group?.id ?? NSNull(),
            "groupName": group?.name ?? NSNull(),
            "updatedAt": Timestamp(date: Date())
        ]
    }

    private func canUndoReservation(for performance: Performance) -> Bool {
        performance.date.timeIntervalSince(Date()) > 48 * 60 * 60
    }

    func reservationsForCurrentUser() -> [Reservation] {
        guard let currentUser = currentUser else { return [] }
        return reservations.filter {
            $0.userId == currentUser.id && $0.status != .canceled
        }
    }

    func reservation(for performance: Performance, user: AppUser) -> Reservation? {
        reservations.first {
            $0.performanceId == performance.id &&
            $0.userId == user.id &&
            $0.status != .canceled
        }
    }

    func activeReservations(for performance: Performance, group: MusicGroup) -> [Reservation] {
        reservations
            .filter {
                $0.performanceId == performance.id &&
                $0.groupId == group.id &&
                $0.status != .canceled
            }
            .sorted { $0.reservedAt < $1.reservedAt }
    }

    func groupReservationsForCurrentLeader(on performance: Performance, matching reservation: Reservation) -> [Reservation] {
        guard currentUser?.isGroupLeader == true,
              let groupId = reservation.groupId,
              groupsForCurrentLeader().contains(where: { $0.id == groupId })
        else {
            return []
        }

        return reservations
            .filter {
                $0.performanceId == performance.id &&
                $0.groupId == groupId &&
                $0.status != .canceled
            }
            .sorted { $0.reservedAt < $1.reservedAt }
    }

    func confirmedReservations(for performance: Performance) -> [Reservation] {
        reservations.filter {
            $0.performanceId == performance.id && $0.status == .confirmed
        }
    }

    func waitlistedReservations(for performance: Performance) -> [Reservation] {
        reservations
            .filter {
                $0.performanceId == performance.id && $0.status == .waitlisted
            }
            .sorted { $0.reservedAt < $1.reservedAt }
    }

    func notAttendedReservations(for performance: Performance) -> [Reservation] {
        reservations
            .filter {
                $0.performanceId == performance.id && $0.status == .notAttended
            }
            .sorted {
                musicianName(for: $0.userId) < musicianName(for: $1.userId)
            }
    }

    func activeReservations(for performance: Performance) -> [Reservation] {
        reservations
            .filter {
                $0.performanceId == performance.id && $0.status != .canceled
            }
            .sorted {
                musicianName(for: $0.userId) < musicianName(for: $1.userId)
            }
    }

    func completionEligibleReservations(for performance: Performance) -> [Reservation] {
        if currentUser?.isAdmin == true {
            return activeReservations(for: performance)
        }

        guard currentUser?.isGroupLeader == true else { return [] }
        let leaderGroupIds = Set(groupsForCurrentLeader().map(\.id))

        return activeReservations(for: performance)
            .filter { reservation in
                reservation.groupId.map { leaderGroupIds.contains($0) } ?? false
            }
    }

    func hasReservationRecords(for performance: Performance) -> Bool {
        reservations.contains { $0.performanceId == performance.id }
    }

    func hasActiveReservationRecords(for performance: Performance) -> Bool {
        reservations.contains {
            $0.performanceId == performance.id && $0.status != .canceled
        }
    }

    func isPastEvent(_ performance: Performance) -> Bool {
        performance.date < Date()
    }

    func needsUpdate(for performance: Performance) -> Bool {
        isPastEvent(performance) && performance.status == .scheduled
    }

    func canCurrentGroupLeaderComplete(_ performance: Performance) -> Bool {
        currentUser?.isGroupLeader == true &&
            !completionEligibleReservations(for: performance).isEmpty
    }

    func canCurrentUserComplete(_ performance: Performance) -> Bool {
        performance.status == .scheduled &&
            isPastEvent(performance) &&
            (currentUser?.isAdmin == true || canCurrentGroupLeaderComplete(performance))
    }

    func adminStatusText(for performance: Performance) -> String {
        if needsUpdate(for: performance) {
            return "Needs Update"
        }

        return performance.status.rawValue
    }

    func canDeletePerformance(_ performance: Performance) -> Bool {
        !isPastEvent(performance) && !hasActiveReservationRecords(for: performance)
    }

    func spotsLeft(for performance: Performance) -> Int {
        max(0, performance.maxMusicians - confirmedReservations(for: performance).count)
    }

    func needsMusicianWarning(for performance: Performance) -> Bool {
        guard performance.status == .scheduled else { return false }
        guard !hasActiveGroupReservation(for: performance) else { return false }

        let now = Date()
        let tenDaysFromNow = Calendar.current.date(byAdding: .day, value: 10, to: now) ?? now

        return performance.date >= now &&
            performance.date <= tenDaysFromNow &&
            confirmedReservations(for: performance).count < 2
    }

    private func hasActiveGroupReservation(for performance: Performance) -> Bool {
        activeReservations(for: performance).contains { $0.groupId != nil }
    }

    func reserve(performance: Performance, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let currentUser = currentUser, currentUser.isMusician else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceCanceled))
            return
        }

        guard reservation(for: performance, user: currentUser) == nil else {
            completion(.failure(AppError.reservationAlreadyExists))
            return
        }

        guard spotsLeft(for: performance) > 0 else {
            completion(.failure(AppError.noSpotsAvailable))
            return
        }

        let documentId = reservationDocumentId(performanceId: performance.id, userId: currentUser.id)
        let data = reservationData(
            performance: performance,
            userId: currentUser.id,
            status: .confirmed,
            reservedByUserId: currentUser.id,
            group: nil
        )

        db.collection("reservations").document(documentId).setData(data, merge: true) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func attendanceNameList(for performance: Performance) -> String {
        let names = performance.attendedMusicianIds
            .map { musicianName(for: $0) }
            .sorted()

        return names.isEmpty ? "No musicians were marked as attended." : names.joined(separator: ", ")
    }

    func seniorCenter(for performance: Performance) -> SeniorCenter? {
        seniorCenters.first { $0.id == performance.seniorCenterId }
    }

    func seniorCenterName(for performance: Performance) -> String {
        seniorCenter(for: performance)?.name ?? "Unknown Senior Center"
    }

    func seniorCenterLocation(for performance: Performance) -> String {
        seniorCenter(for: performance)?.location ?? "No center location found."
    }

    func reserveGroup(
        _ group: MusicGroup,
        for performance: Performance,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isMusician, currentUser.isGroupLeader else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceCanceled))
            return
        }

        let availableSpots = spotsLeft(for: performance)

        guard availableSpots > 0 else {
            completion(.failure(AppError.noSpotsAvailable))
            return
        }

        let activeUserIds = Set(
            reservations
                .filter { $0.performanceId == performance.id && $0.status != .canceled }
                .map(\.userId)
        )
        let eligibleMemberIds = group.memberIds.filter {
            !activeUserIds.contains($0)
        }

        guard !eligibleMemberIds.isEmpty else {
            completion(.failure(AppError.groupMembersAlreadyReserved))
            return
        }

        let memberIdsToReserve = Array(eligibleMemberIds.prefix(availableSpots))
        let batch = db.batch()
        let performanceDocument = db.collection("performances").document(performance.id)
        batch.setData([
            "completionLeaderIds": completionLeaderIds(for: performance, addingGroup: group),
            "updatedAt": Timestamp(date: Date())
        ], forDocument: performanceDocument, merge: true)

        for memberId in memberIdsToReserve {
            let documentId = reservationDocumentId(performanceId: performance.id, userId: memberId)
            let document = db.collection("reservations").document(documentId)
            let data = reservationData(
                performance: performance,
                userId: memberId,
                status: .confirmed,
                reservedByUserId: currentUser.id,
                group: group
            )
            batch.setData(data, forDocument: document, merge: true)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(memberIdsToReserve.count))
            }
        }
    }

    func reserveGroupAsAdmin(
        _ group: MusicGroup,
        for performance: Performance,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        guard currentUser?.isAdmin == true else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceCanceled))
            return
        }

        let leaderId = group.leaderProfileId ?? group.leaderId
        guard users.contains(where: { $0.id == leaderId && $0.isMusician && $0.isGroupLeader && !$0.isDisabled }) else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        let availableSpots = spotsLeft(for: performance)

        guard availableSpots > 0 else {
            completion(.failure(AppError.noSpotsAvailable))
            return
        }

        let activeUserIds = Set(
            reservations
                .filter { $0.performanceId == performance.id && $0.status != .canceled }
                .map(\.userId)
        )
        let eligibleMemberIds = group.memberIds.filter {
            !activeUserIds.contains($0)
        }

        guard !eligibleMemberIds.isEmpty else {
            completion(.failure(AppError.groupMembersAlreadyReserved))
            return
        }

        let memberIdsToReserve = Array(eligibleMemberIds.prefix(availableSpots))
        let batch = db.batch()
        let performanceDocument = db.collection("performances").document(performance.id)
        batch.setData([
            "completionLeaderIds": completionLeaderIds(for: performance, addingGroup: group),
            "updatedAt": Timestamp(date: Date())
        ], forDocument: performanceDocument, merge: true)

        for memberId in memberIdsToReserve {
            let documentId = reservationDocumentId(performanceId: performance.id, userId: memberId)
            let document = db.collection("reservations").document(documentId)
            let data = reservationData(
                performance: performance,
                userId: memberId,
                status: .confirmed,
                reservedByUserId: leaderId,
                group: group
            )
            batch.setData(data, forDocument: document, merge: true)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(memberIdsToReserve.count))
            }
        }
    }

    func cancelGroupReservationAsAdmin(
        group: MusicGroup,
        for performance: Performance,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isAdmin else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceCanceled))
            return
        }

        let groupReservations = activeReservations(for: performance, group: group)

        guard !groupReservations.isEmpty else {
            completion(.failure(AppError.missingReservation))
            return
        }

        let batch = db.batch()
        let now = Timestamp(date: Date())
        let performanceDocument = db.collection("performances").document(performance.id)
        batch.setData([
            "completionLeaderIds": completionLeaderIds(for: performance, excludingGroupIds: [group.id]),
            "updatedAt": now
        ], forDocument: performanceDocument, merge: true)

        for reservation in groupReservations {
            let document = db.collection("reservations").document(reservation.id)
            batch.updateData([
                "status": ReservationStatus.canceled.firestoreValue,
                "canceledAt": now,
                "canceledBy": currentUser.id,
                "updatedAt": now
            ], forDocument: document)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func replaceGroupReservationAsAdmin(
        from existingGroup: MusicGroup,
        to newGroup: MusicGroup,
        for performance: Performance,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isAdmin else {
            completion(.failure(AppError.adminRequired))
            return
        }

        guard performance.status == .scheduled else {
            completion(.failure(AppError.performanceCanceled))
            return
        }

        let existingReservations = activeReservations(for: performance, group: existingGroup)

        guard !existingReservations.isEmpty else {
            completion(.failure(AppError.missingReservation))
            return
        }

        let leaderId = newGroup.leaderProfileId ?? newGroup.leaderId
        guard users.contains(where: { $0.id == leaderId && $0.isMusician && $0.isGroupLeader && !$0.isDisabled }) else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        let existingUserIds = Set(existingReservations.map(\.userId))
        let confirmedSpotsBeingRemoved = existingReservations.filter { $0.status == .confirmed }.count
        let availableSpots = spotsLeft(for: performance) + confirmedSpotsBeingRemoved

        guard availableSpots > 0 else {
            completion(.failure(AppError.noSpotsAvailable))
            return
        }

        let activeUserIdsAfterRemoval = Set(
            reservations
                .filter {
                    $0.performanceId == performance.id &&
                    $0.status != .canceled &&
                    !existingUserIds.contains($0.userId)
                }
                .map(\.userId)
        )
        let eligibleMemberIds = newGroup.memberIds.filter {
            !activeUserIdsAfterRemoval.contains($0)
        }

        guard !eligibleMemberIds.isEmpty else {
            completion(.failure(AppError.groupMembersAlreadyReserved))
            return
        }

        let memberIdsToReserve = Array(eligibleMemberIds.prefix(availableSpots))
        let batch = db.batch()
        let now = Timestamp(date: Date())
        let performanceDocument = db.collection("performances").document(performance.id)
        batch.setData([
            "completionLeaderIds": completionLeaderIds(
                for: performance,
                excludingGroupIds: [existingGroup.id],
                addingGroup: newGroup
            ),
            "updatedAt": now
        ], forDocument: performanceDocument, merge: true)

        for reservation in existingReservations {
            let document = db.collection("reservations").document(reservation.id)
            batch.updateData([
                "status": ReservationStatus.canceled.firestoreValue,
                "canceledAt": now,
                "canceledBy": currentUser.id,
                "updatedAt": now
            ], forDocument: document)
        }

        for memberId in memberIdsToReserve {
            let documentId = reservationDocumentId(performanceId: performance.id, userId: memberId)
            let document = db.collection("reservations").document(documentId)
            let data = reservationData(
                performance: performance,
                userId: memberId,
                status: .confirmed,
                reservedByUserId: leaderId,
                group: newGroup
            )
            batch.setData(data, forDocument: document, merge: true)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(memberIdsToReserve.count))
            }
        }
    }

    func cancelReservation(
        for performance: Performance,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser else {
            completion(.failure(AppError.missingUserProfile))
            return
        }

        guard canUndoReservation(for: performance) else {
            completion(.failure(AppError.reservationUndoWindowClosed))
            return
        }

        guard let reservation = reservation(for: performance, user: currentUser) else {
            completion(.failure(AppError.missingReservation))
            return
        }

        db.collection("reservations").document(reservation.id).updateData([
            "status": ReservationStatus.canceled.firestoreValue,
            "canceledAt": Timestamp(date: Date()),
            "canceledBy": currentUser.id,
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func cancelGroupReservation(
        group: MusicGroup,
        for performance: Performance,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isMusician, currentUser.isGroupLeader else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        guard canUndoReservation(for: performance) else {
            completion(.failure(AppError.reservationUndoWindowClosed))
            return
        }

        let groupReservations = activeReservations(for: performance, group: group)

        guard !groupReservations.isEmpty else {
            completion(.failure(AppError.missingReservation))
            return
        }

        let batch = db.batch()
        let performanceDocument = db.collection("performances").document(performance.id)
        batch.setData([
            "completionLeaderIds": completionLeaderIds(for: performance, excludingGroupIds: [group.id]),
            "updatedAt": Timestamp(date: Date())
        ], forDocument: performanceDocument, merge: true)

        for reservation in groupReservations {
            let document = db.collection("reservations").document(reservation.id)
            batch.updateData([
                "status": ReservationStatus.canceled.firestoreValue,
                "canceledAt": Timestamp(date: Date()),
                "canceledBy": currentUser.id,
                "updatedAt": Timestamp(date: Date())
            ], forDocument: document)
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func acceptCanceledReservation(
        _ reservation: Reservation,
        for performance: Performance,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.id == reservation.userId else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        guard performance.isCanceled else {
            completion(.failure(AppError.performanceNotCanceled))
            return
        }

        db.collection("reservations").document(reservation.id).updateData([
            "status": ReservationStatus.canceled.firestoreValue,
            "cancellationAcceptedAt": Timestamp(date: Date()),
            "cancellationAcceptedBy": currentUser.id,
            "updatedAt": Timestamp(date: Date())
        ]) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func acceptCanceledGroupReservation(
        for performance: Performance,
        matching reservation: Reservation,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard currentUser?.isGroupLeader == true else {
            completion(.failure(AppError.groupLeaderRequired))
            return
        }

        guard performance.isCanceled else {
            completion(.failure(AppError.performanceNotCanceled))
            return
        }

        let groupReservations = groupReservationsForCurrentLeader(on: performance, matching: reservation)

        guard !groupReservations.isEmpty else {
            completion(.failure(AppError.missingReservation))
            return
        }

        let batch = db.batch()

        for reservation in groupReservations {
            batch.updateData([
                "status": ReservationStatus.canceled.firestoreValue,
                "cancellationAcceptedAt": Timestamp(date: Date()),
                "cancellationAcceptedBy": currentUser?.id ?? "",
                "updatedAt": Timestamp(date: Date())
            ], forDocument: db.collection("reservations").document(reservation.id))
        }

        batch.commit { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func musicianName(for userId: String) -> String {
        users.first(where: { $0.id == userId })?.name ?? "Unknown Musician"
    }

    func musicianInstrument(for userId: String) -> String {
        users.first(where: { $0.id == userId })?.instrument ?? "Unknown Instrument"
    }

    func musicianName(for reservation: Reservation) -> String {
        if let user = users.first(where: { $0.id == reservation.userId }) {
            return user.name
        }

        if let groupId = reservation.groupId,
           let group = groups.first(where: { $0.id == groupId }),
           let member = group.members.first(where: { $0.id == reservation.userId }) {
            return member.name
        }

        return "Unknown Musician"
    }

    func musicianInstrument(for reservation: Reservation) -> String {
        if let user = users.first(where: { $0.id == reservation.userId }) {
            return user.instrument
        }

        if let groupId = reservation.groupId,
           let group = groups.first(where: { $0.id == groupId }),
           let member = group.members.first(where: { $0.id == reservation.userId }),
           !member.instrument.isEmpty {
            return member.instrument
        }

        return "Unknown Instrument"
    }

    func groupName(for reservation: Reservation) -> String? {
        guard reservation.groupId != nil else { return nil }
        return reservation.groupName?.isEmpty == false ? reservation.groupName : "Unknown Group"
    }

    func groupSignupLeaderName(for reservation: Reservation) -> String? {
        guard reservation.groupId != nil else { return nil }
        return musicianName(for: reservation.reservedByUserId)
    }

    // MARK: Firestore Event Comments

    private func listenForComments() {
        commentListener?.remove()

        commentListener = db.collection("eventComments")
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                if error != nil {
                    return
                }

                let loadedComments = snapshot?.documents.compactMap { document in
                    self.eventComment(from: document)
                } ?? []

                DispatchQueue.main.async {
                    self.eventComments = loadedComments
                }
            }
    }

    private func eventComment(from document: QueryDocumentSnapshot) -> EventComment? {
        let data = document.data()

        guard
            let performanceId = data["performanceId"] as? String,
            let userId = data["userId"] as? String,
            let comment = data["comment"] as? String
        else {
            return nil
        }

        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue() ?? Date()
        let updatedAt = (data["updatedAt"] as? Timestamp)?.dateValue() ?? createdAt

        return EventComment(
            id: document.documentID,
            performanceId: performanceId,
            userId: userId,
            comment: comment,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func eventCommentDocumentId(performanceId: String, userId: String) -> String {
        "\(performanceId)_\(userId)"
    }

    func comments(for performance: Performance) -> [EventComment] {
        eventComments
            .filter { $0.performanceId == performance.id }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func currentUserComment(for performance: Performance) -> EventComment? {
        guard let currentUser = currentUser else { return nil }

        return eventComments.first {
            $0.performanceId == performance.id &&
            $0.userId == currentUser.id
        }
    }

    func canComment(on performance: Performance) -> Bool {
        performance.status != .canceled && performance.date <= Date()
    }

    func saveComment(
        for performance: Performance,
        comment: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.isMusician else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        guard canComment(on: performance) else {
            completion(.failure(AppError.eventNotStarted))
            return
        }

        let cleanComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanComment.isEmpty else {
            completion(.failure(AppError.emptyComment))
            return
        }

        let documentId = eventCommentDocumentId(performanceId: performance.id, userId: currentUser.id)
        let existingComment = currentUserComment(for: performance)
        let now = Timestamp(date: Date())
        let data: [String: Any] = [
            "performanceId": performance.id,
            "userId": currentUser.id,
            "comment": cleanComment,
            "createdAt": existingComment == nil ? now : Timestamp(date: existingComment?.createdAt ?? Date()),
            "updatedAt": now
        ]

        db.collection("eventComments").document(documentId).setData(data, merge: true) { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func deleteComment(
        _ comment: EventComment,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let currentUser = currentUser, currentUser.id == comment.userId else {
            completion(.failure(AppError.musicianRequired))
            return
        }

        db.collection("eventComments").document(comment.id).delete { error in
            if let error = error {
                completion(.failure(error))
            } else {
                completion(.success(()))
            }
        }
    }

    func memberNames(for group: MusicGroup) -> String {
        group.members
            .map(\.name)
            .joined(separator: ", ")
    }

    private func seedData() {
        let admin = AppUser(
            id: "demo-admin",
            name: "Chords for Good Admin",
            email: "admin@chordsforgood.org",
            isAdmin: true,
            isMusician: false,
            instrument: "",
            isGroupLeader: false,
            isDisabled: false
        )

        let musician1 = AppUser(
            id: "demo-musician-1",
            name: "Anika Rao",
            email: "anika@example.com",
            isAdmin: false,
            isMusician: true,
            instrument: "Flute",
            isGroupLeader: true,
            isDisabled: false
        )

        let musician2 = AppUser(
            id: "demo-musician-2",
            name: "Leo Chen",
            email: "leo@example.com",
            isAdmin: false,
            isMusician: true,
            instrument: "Piano",
            isGroupLeader: false,
            isDisabled: false
        )

        users = [admin, musician1, musician2]

        performances = []
    }
}

enum AppError: LocalizedError {
    case missingUserId
    case missingUserEmail
    case missingUserProfile
    case adminRequired
    case musicianRequired
    case groupLeaderRequired
    case groupMembersRequired
    case accountAccessRequired
    case instrumentRequired
    case lastAdminRequired
    case userProfileAlreadyExists
    case userDisabled
    case temporaryPasswordTooShort
    case missingFirebaseConfiguration
    case performanceCanceled
    case reservationAlreadyExists
    case noSpotsAvailable
    case groupMembersAlreadyReserved
    case reservationUndoWindowClosed
    case missingReservation
    case eventNotStarted
    case emptyComment
    case eventHasReservations
    case pastEventCannotBeDeleted
    case performanceNotCanceled
    case adminOrGroupLeaderRequired
    case performanceAlreadyFinalized
    case emptyCompletionUpdate
    case calendarAccessDenied
    case noWritableCalendar
    case reminderUnavailable
    case missingSeniorCenter
    case missingSeniorCenterEmail
    case emailComposeUnavailable

    var errorDescription: String? {
        switch self {
        case .missingUserId:
            return "Could not find the Firebase user ID."
        case .missingUserEmail:
            return "Could not find the Firebase user email."
        case .missingUserProfile:
            return "This account exists in Firebase Auth, but no user profile was found in Firestore."
        case .adminRequired:
            return "Only admin accounts can manage this."
        case .musicianRequired:
            return "Only musician accounts can perform this action."
        case .groupLeaderRequired:
            return "A group leader is required for this action."
        case .groupMembersRequired:
            return "Please select at least one musician for the group."
        case .accountAccessRequired:
            return "A user must be an admin, a musician, or both."
        case .instrumentRequired:
            return "Please enter an instrument for a musician."
        case .lastAdminRequired:
            return "There must be at least one active admin in the system."
        case .userProfileAlreadyExists:
            return "A user profile already exists for that email address."
        case .userDisabled:
            return "This user account has been disabled."
        case .temporaryPasswordTooShort:
            return "Temporary password must be at least 6 characters."
        case .missingFirebaseConfiguration:
            return "Firebase is not configured for user creation."
        case .performanceCanceled:
            return "This event is not available for reservations."
        case .reservationAlreadyExists:
            return "This musician already has a reservation for this event."
        case .noSpotsAvailable:
            return "There are no open spots available for this event."
        case .groupMembersAlreadyReserved:
            return "Every available musician in this group already has a reservation for this event."
        case .reservationUndoWindowClosed:
            return "This event is within 48 hours. Please email the admin to discuss options."
        case .missingReservation:
            return "No active reservation was found for this action."
        case .eventNotStarted:
            return "Comments can be posted after the event has started."
        case .emptyComment:
            return "Please enter a comment before saving."
        case .eventHasReservations:
            return "This event has musician signups and cannot be deleted. Cancel the event instead."
        case .pastEventCannotBeDeleted:
            return "Past events cannot be deleted. Cancel the event instead."
        case .performanceNotCanceled:
            return "This event has not been canceled."
        case .adminOrGroupLeaderRequired:
            return "Only an admin or eligible group leader can complete this event."
        case .performanceAlreadyFinalized:
            return "This event has already been completed or canceled."
        case .emptyCompletionUpdate:
            return "Please enter an update before completing the event."
        case .calendarAccessDenied:
            return "Calendar access is needed to add this event. Please allow calendar access in Settings."
        case .noWritableCalendar:
            return "No writable calendar was found on this iPhone."
        case .reminderUnavailable:
            return "Reminder emails can only be created for upcoming scheduled events."
        case .missingSeniorCenter:
            return "Could not find the senior center for this event."
        case .missingSeniorCenterEmail:
            return "This senior center does not have any contact emails."
        case .emailComposeUnavailable:
            return "Could not open an email app on this iPhone."
        }
    }
}

// MARK: - Root View

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()

    var body: some View {
        Group {
            if viewModel.isLoadingAuthState {
                LoadingView()
            } else if let user = viewModel.currentUser {
                if user.isAdmin {
                    AdminTabView()
                        .environmentObject(viewModel)
                } else if user.isMusician {
                    MusicianTabView()
                        .environmentObject(viewModel)
                } else {
                    LoginView()
                        .environmentObject(viewModel)
                }
            } else {
                LoginView()
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
        .navigationViewStyle(.stack)
    }
}

struct LoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            BrandLogoMark(size: 76)

            ProgressView()
                .tint(Brand.gold)

            Text("Loading Chords for Good...")
                .foregroundColor(Brand.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.background.ignoresSafeArea())
    }
}

// MARK: - Login

struct PrimaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding()
            .background(configuration.isPressed ? Brand.primary.opacity(0.85) : Brand.primaryButton)
            .foregroundColor(.white)
            .cornerRadius(14)
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding()
            .background(configuration.isPressed ? Brand.gold.opacity(0.28) : Brand.surface)
            .foregroundColor(Brand.primary)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Brand.gold.opacity(0.55), lineWidth: 1)
            )
            .cornerRadius(14)
    }
}

struct LoginView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    @State private var email = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var errorMessage = ""
    @State private var showValidationError = false
    @State private var isShowingPassword = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        BrandLogoMark(size: 92)

                        Text("Chords for Good")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                            .foregroundColor(Brand.primary)

                        Text("Harnessing music to promote well-being")
                            .font(.subheadline)
                            .foregroundColor(Brand.secondaryText)
                    }
                    .padding(.top, 32)

                    VStack(spacing: 14) {
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .autocapitalization(.none)
                            .textFieldStyle(RoundedBorderTextFieldStyle())

                        HStack(spacing: 8) {
                            Group {
                                if isShowingPassword {
                                    TextField("Password", text: $password)
                                } else {
                                    SecureField("Password", text: $password)
                                }
                            }
                            .textContentType(.password)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)

                            Button {
                                isShowingPassword.toggle()
                            } label: {
                                Image(systemName: isShowingPassword ? "eye.slash" : "eye")
                                    .foregroundColor(Brand.secondaryText)
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isShowingPassword ? "Hide password" : "Show password")
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 38)
                        .background(Color(.systemBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color(.separator), lineWidth: 0.8)
                        )
                    }

                    if showValidationError {
                        Text(validationText)
                            .font(.footnote)
                            .foregroundColor(Brand.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(Brand.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button(action: submit) {
                        HStack {
                            if isSubmitting {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text("Log In")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(isSubmitting ? Brand.muted : Brand.primaryButton)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                    }
                    .disabled(isSubmitting)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Important")
                            .font(.headline)
                            .foregroundColor(Brand.primary)
                        Text("Accounts are created by a Chords for Good admin.")
                        Text("For information, email info@chordsforgood.org.")
                    }
                    .font(.footnote)
                    .foregroundColor(Brand.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Brand.surface)
                    .cornerRadius(14)

                    VStack(spacing: 12) {
                        NavigationLink {
                            PublicUpcomingEventsView()
                                .environmentObject(viewModel)
                        } label: {
                            Label("See Upcoming Events", systemImage: "calendar")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryActionButtonStyle())

                        NavigationLink {
                            PublicLearnMoreView()
                        } label: {
                            Label("Learn More", systemImage: "music.note.list")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                    }

                    Spacer()
                }
                .padding()
            }
            .background(Brand.background.ignoresSafeArea())
            .navigationTitle("Welcome")
        }
        .tint(Brand.primary)
        .navigationViewStyle(.stack)
    }

    private var validationText: String {
        "Please enter your email and password."
    }

    private func submit() {
        errorMessage = ""
        showValidationError = false

        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanEmail.isEmpty, password.count >= 6 else {
            showValidationError = true
            return
        }

        isSubmitting = true

        viewModel.signIn(email: cleanEmail, password: password) { result in
            isSubmitting = false

            switch result {
            case .success:
                errorMessage = ""
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct PublicUpcomingEventsView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        List {
            if viewModel.publicUpcomingPerformances.isEmpty {
                Text("No upcoming public events are listed yet.")
                    .foregroundColor(Brand.secondaryText)
                    .listRowBackground(Brand.surface)
            } else {
                ForEach(viewModel.publicUpcomingPerformances) { performance in
                    PublicPerformanceRow(performance: performance)
                        .environmentObject(viewModel)
                        .listRowBackground(Brand.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.background)
        .navigationTitle("Upcoming Events")
    }
}

struct PublicPerformanceRow: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let performance: Performance

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(performance.formattedDate)
                .font(.headline)
                .foregroundColor(Brand.primary)

            Text(viewModel.seniorCenterName(for: performance))
                .font(.subheadline)
                .foregroundColor(.primary)

            Text(viewModel.seniorCenterLocation(for: performance))
                .font(.caption)
                .foregroundColor(Brand.secondaryText)

            if !performance.title.isEmpty {
                Text(performance.title)
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
            }
        }
        .padding(.vertical, 6)
    }
}

struct PublicLearnMoreView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    BrandLogoMark(size: 72)

                    Text("Chords for Good")
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .foregroundColor(Brand.primary)

                    Text("Harnessing music to promote well-being and mental health")
                        .font(.headline)
                        .foregroundColor(Brand.secondaryText)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("About")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(Brand.primary)

                    Text("Chords for Good connects high school students with volunteer opportunities at senior centers, where they share their musical talents with older adults.")

                    Text("The organization fosters intergenerational relationships, enhances quality of life for seniors, and builds community through music.")
                }
                .foregroundColor(.primary)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Impact")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(Brand.primary)

                    Label("50+ events", systemImage: "calendar")
                    Label("20+ senior centers", systemImage: "building.2")
                    Label("500+ seniors reached", systemImage: "heart")
                    Label("Youth musicians sharing live music", systemImage: "music.note")
                }
                .foregroundColor(Brand.secondaryText)

                Button {
                    openInfoEmail()
                } label: {
                    Label("Email for More Information", systemImage: "envelope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryActionButtonStyle())
            }
            .padding()
        }
        .background(Brand.background.ignoresSafeArea())
        .navigationTitle("Learn More")
    }

    private func openInfoEmail() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "info@chordsforgood.org"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Information about Chords for Good")
        ]

        if let url = components.url {
            openURL(url)
        }
    }
}

// MARK: - Musician Views

struct MusicianTabView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        TabView {
            PerformanceListView()
                .tabItem {
                    Label("Events", systemImage: "calendar")
                }

            MyReservationsView()
                .tabItem {
                    Label("My Spots", systemImage: "checkmark.circle")
                }

            GroupLeaderGroupsView()
                .tabItem {
                    Label("Groups", systemImage: "person.3.sequence")
                }

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }
        }
    }
}

struct PerformanceListView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        NavigationView {
            List {
                if !viewModel.performanceLoadError.isEmpty {
                    Text(viewModel.performanceLoadError)
                        .foregroundColor(Brand.red)
                        .listRowBackground(Brand.surface)
                }

                if viewModel.upcomingPerformances.isEmpty {
                    Text("No upcoming events are available yet.")
                        .foregroundColor(Brand.secondaryText)
                        .listRowBackground(Brand.surface)
                } else {
                    ForEach(viewModel.upcomingPerformances) { performance in
                        NavigationLink(destination: PerformanceDetailView(performance: performance)) {
                            PerformanceRowView(performance: performance)
                        }
                        .listRowBackground(Brand.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Upcoming")
        }
        .tint(Brand.primary)
        .navigationViewStyle(.stack)
    }
}

struct PerformanceRowView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let performance: Performance

    private var statusText: String {
        viewModel.adminStatusText(for: performance)
    }

    private var statusBackground: Color {
        if performance.isCanceled || viewModel.needsUpdate(for: performance) {
            return Brand.red
        }

        if performance.isCompleted {
            return Brand.softGreen
        }

        return Brand.gold.opacity(0.18)
    }

    private var statusForeground: Color {
        if performance.isCanceled || viewModel.needsUpdate(for: performance) {
            return .white
        }

        return Brand.primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(performance.title)
                .font(.headline)
                .foregroundColor(Brand.primary)

            Text(viewModel.seniorCenterName(for: performance))
                .font(.subheadline)
                .foregroundColor(Brand.secondaryText)

            Label(performance.formattedDate, systemImage: "clock")
                .font(.caption)
                .foregroundColor(Brand.secondaryText)

            if viewModel.needsMusicianWarning(for: performance) {
                Label("Not sufficient musicians", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Brand.red)
            }

            HStack {
                Text(performance.isCanceled || performance.isCompleted || viewModel.needsUpdate(for: performance) ? statusText : "\(viewModel.spotsLeft(for: performance)) spots left")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(statusForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(statusBackground)
                    .cornerRadius(10)

                if !performance.isCanceled && !performance.isCompleted && !viewModel.needsUpdate(for: performance) {
                    Text("Max \(performance.maxMusicians)")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

struct PerformanceDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let performance: Performance

    @State private var selectedGroupId = ""
    @State private var reservationErrorMessage = ""
    @State private var reservationSuccessMessage = ""
    @State private var isSavingReservation = false
    @State private var completionComment = ""
    @State private var commentMessage = ""
    @State private var isSavingComment = false
    @State private var isShowingCompleteSheet = false

    private var displayedPerformance: Performance {
        viewModel.performances.first(where: { $0.id == performance.id }) ?? performance
    }

    private var currentReservation: Reservation? {
        guard let currentUser = viewModel.currentUser else { return nil }
        return viewModel.reservation(for: displayedPerformance, user: currentUser)
    }

    private var leaderGroups: [MusicGroup] {
        viewModel.groupsForCurrentLeader()
    }

    private var assignedLeaderGroups: [MusicGroup] {
        leaderGroups.filter { group in
            !viewModel.activeReservations(for: displayedPerformance, group: group).isEmpty
        }
    }

    private var visibleLeaderGroups: [MusicGroup] {
        if shouldHideIndividualSpotForAssignedGroup {
            return assignedLeaderGroups
        }

        return leaderGroups
    }

    private var selectedGroup: MusicGroup? {
        visibleLeaderGroups.first(where: { $0.id == selectedGroupId }) ??
            assignedLeaderGroups.first ??
            visibleLeaderGroups.first
    }

    private var canShowUndoReservationOptions: Bool {
        displayedPerformance.date.timeIntervalSince(Date()) > 24 * 60 * 60
    }

    private var shouldHideIndividualSpotForAssignedGroup: Bool {
        !canShowUndoReservationOptions &&
            viewModel.currentUser?.isGroupLeader == true &&
            !assignedLeaderGroups.isEmpty
    }

    private var currentUserUsesCompletionFlow: Bool {
        guard let currentUser = viewModel.currentUser else { return false }
        return currentUser.isAdmin || currentUser.isGroupLeader
    }

    private var currentUserCanPostEventComment: Bool {
        guard let currentUser = viewModel.currentUser else { return false }
        return currentUser.isMusician && !currentUserUsesCompletionFlow
    }

    private var shouldShowPostEventActionSection: Bool {
        viewModel.canCurrentUserComplete(displayedPerformance) ||
            (currentUserCanPostEventComment && viewModel.canComment(on: displayedPerformance))
    }

    var body: some View {
        let performance = displayedPerformance

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(performance.title)
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .foregroundColor(Brand.primary)

                    Text(viewModel.seniorCenterName(for: performance))
                        .font(.title3)
                        .foregroundColor(Brand.secondaryText)
                }

                if viewModel.needsMusicianWarning(for: performance) {
                    Label("Not sufficient musicians", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundColor(Brand.red)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Brand.red.opacity(0.12))
                        .cornerRadius(14)
                }

                if performance.isCanceled {
                    InfoCard(title: "Canceled", systemImage: "xmark.circle") {
                        Text(performance.cancellationReason ?? "No cancellation reason was provided.")
                            .foregroundColor(Brand.secondaryText)
                    }
                } else {
                    if !reservationErrorMessage.isEmpty {
                        Text(reservationErrorMessage)
                            .foregroundColor(Brand.red)
                    }

                    if !reservationSuccessMessage.isEmpty {
                        Text(reservationSuccessMessage)
                            .foregroundColor(Brand.primary)
                    }

                    if shouldShowPostEventActionSection {
                        postEventActionSection(for: performance)
                    }

                    if !shouldHideIndividualSpotForAssignedGroup {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("One Spot", systemImage: "person.crop.circle.badge.plus")
                                .font(.headline)
                                .foregroundColor(Brand.primary)

                            if let reservation = currentReservation {
                                Text("Your status: \(reservation.status.rawValue)")
                                    .foregroundColor(Brand.secondaryText)

                                if canShowUndoReservationOptions {
                                    Button(action: cancelOneSpot) {
                                        Text(reservation.groupId == nil ? "Undo One-Spot Reservation" : "Undo Reservation")
                                            .fontWeight(.semibold)
                                            .frame(maxWidth: .infinity)
                                            .padding()
                                    }
                                    .background(Brand.red)
                                    .foregroundColor(.white)
                                    .cornerRadius(14)
                                    .disabled(isSavingReservation)
                                }
                            } else {
                                Button(action: reserveOneSpot) {
                                    Text(viewModel.spotsLeft(for: performance) > 0 ? "Reserve One Spot" : "No Spots Available")
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity)
                                        .padding()
                                }
                                .background(Brand.primaryButton)
                                .foregroundColor(.white)
                                .cornerRadius(14)
                                .disabled(isSavingReservation)
                            }
                        }
                        .padding()
                        .background(Brand.surface)
                        .cornerRadius(16)
                    }

                    if viewModel.currentUser?.isGroupLeader == true, !visibleLeaderGroups.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Group Reservation", systemImage: "person.3.sequence")
                                .font(.headline)
                                .foregroundColor(Brand.primary)

                            if visibleLeaderGroups.count > 1 {
                                Picker("Group", selection: $selectedGroupId) {
                                    ForEach(visibleLeaderGroups) { group in
                                        Text(group.name).tag(group.id)
                                    }
                                }
                                .pickerStyle(.menu)
                            }

                            if let group = selectedGroup {
                                let groupReservations = viewModel.activeReservations(for: performance, group: group)
                                if groupReservations.isEmpty {
                                    Text("Reserve up to \(min(group.memberIds.count, viewModel.spotsLeft(for: performance))) spot(s) for \(group.name).")
                                        .foregroundColor(Brand.secondaryText)

                                    Button(action: reserveSelectedGroup) {
                                        Text("Reserve Group")
                                            .fontWeight(.semibold)
                                            .frame(maxWidth: .infinity)
                                            .padding()
                                    }
                                    .background(Brand.primaryButton)
                                    .foregroundColor(.white)
                                    .cornerRadius(14)
                                    .disabled(isSavingReservation)
                                } else {
                                    Text("\(groupReservations.count) spot(s) reserved for \(group.name).")
                                        .foregroundColor(Brand.secondaryText)

                                    if viewModel.currentUser?.isAdmin == true {
                                        Text(groupReservations
                                            .map { viewModel.musicianName(for: $0.userId) }
                                            .joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundColor(Brand.secondaryText)
                                    }

                                    if canShowUndoReservationOptions {
                                        Button(action: cancelSelectedGroupReservation) {
                                            Text("Undo Group Reservation")
                                                .fontWeight(.semibold)
                                                .frame(maxWidth: .infinity)
                                                .padding()
                                        }
                                        .background(Brand.red)
                                        .foregroundColor(.white)
                                        .cornerRadius(14)
                                        .disabled(isSavingReservation)
                                    }
                                }
                            }
                        }
                        .padding()
                        .background(Brand.surface)
                        .cornerRadius(16)
                    } else if viewModel.currentUser?.isGroupLeader == true {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Group Reservation", systemImage: "person.3.sequence")
                                .font(.headline)
                                .foregroundColor(Brand.primary)

                            if !viewModel.groupLoadError.isEmpty {
                                Text(viewModel.groupLoadError)
                                    .foregroundColor(Brand.red)
                            } else {
                                Text("Ask an admin to assign a group, then return to reserve spots for that group.")
                                    .foregroundColor(Brand.secondaryText)
                            }
                        }
                        .padding()
                        .background(Brand.surface)
                        .cornerRadius(16)
                    }
                }

                InfoCard(title: "Date & Time", systemImage: "calendar") {
                    Text(performance.formattedDate)
                    Text("Duration: \(performance.durationMinutes) minutes")
                        .foregroundColor(Brand.secondaryText)
                }

                InfoCard(title: "Location", systemImage: "mappin.and.ellipse") {
                    Text(viewModel.seniorCenterLocation(for: performance))
                }

                InfoCard(title: "Availability", systemImage: "person.3") {
                    Text("\(viewModel.confirmedReservations(for: performance).count) of \(performance.maxMusicians) spots reserved")
                    Text("\(viewModel.spotsLeft(for: performance)) spots left")
                        .foregroundColor(Brand.secondaryText)
                }

                InfoCard(title: "Notes", systemImage: "note.text") {
                    Text(performance.notes.isEmpty ? "No notes added." : performance.notes)
                }
            }
            .padding()
            .padding(.bottom, 48)
        }
        .scrollIndicators(.visible)
        .background(Brand.background.ignoresSafeArea())
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if selectedGroupId.isEmpty {
                selectedGroupId = selectedGroup?.id ?? ""
            }

            completionComment = viewModel.currentUserComment(for: performance)?.comment ?? ""
        }
        .sheet(isPresented: $isShowingCompleteSheet) {
            CompletePerformanceView(performance: displayedPerformance)
                .environmentObject(viewModel)
        }
    }

    @ViewBuilder
    private func postEventActionSection(for performance: Performance) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(currentUserUsesCompletionFlow ? "Complete Event" : "Event Comment", systemImage: "checkmark.seal")
                .font(.headline)
                .foregroundColor(Brand.primary)

            if currentUserUsesCompletionFlow {
                Button {
                    isShowingCompleteSheet = true
                } label: {
                    Text("Complete Event")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .background(Brand.primaryButton)
                .foregroundColor(.white)
                .cornerRadius(14)
            } else {
                TextField("Post a comment about this event", text: $completionComment, axis: .vertical)
                    .lineLimit(3...6)
                    .textFieldStyle(RoundedBorderTextFieldStyle())

                if !commentMessage.isEmpty {
                    Text(commentMessage)
                        .font(.caption)
                        .foregroundColor(commentMessage == "Comment saved." || commentMessage == "Comment deleted." ? Brand.primary : Brand.red)
                }

                HStack {
                    Button(action: saveCompletionComment) {
                        Text(viewModel.currentUserComment(for: performance) == nil ? "Post Comment" : "Update Comment")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding()
                    }
                    .background(Brand.primaryButton)
                    .foregroundColor(.white)
                    .cornerRadius(14)
                    .disabled(isSavingComment)

                    if viewModel.currentUserComment(for: performance) != nil {
                        Button(action: deleteCompletionComment) {
                            Image(systemName: "trash")
                                .frame(width: 44, height: 44)
                        }
                        .background(Brand.red)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                        .disabled(isSavingComment)
                    }
                }
            }
        }
        .padding()
        .background(Brand.surface)
        .cornerRadius(16)
        .onAppear {
            completionComment = viewModel.currentUserComment(for: performance)?.comment ?? ""
        }
        .onChange(of: viewModel.currentUserComment(for: performance)?.comment ?? "") { _, newValue in
            completionComment = newValue
        }
    }

    private func reserveOneSpot() {
        reservationErrorMessage = ""
        reservationSuccessMessage = ""
        isSavingReservation = true

        viewModel.reserve(performance: displayedPerformance) { result in
            isSavingReservation = false

            switch result {
            case .success:
                reservationSuccessMessage = "Reservation saved."
            case .failure(let error):
                reservationErrorMessage = error.localizedDescription
            }
        }
    }

    private func cancelOneSpot() {
        reservationErrorMessage = ""
        reservationSuccessMessage = ""
        isSavingReservation = true

        viewModel.cancelReservation(for: displayedPerformance) { result in
            isSavingReservation = false

            switch result {
            case .success:
                reservationSuccessMessage = "Reservation undone."
            case .failure(let error):
                reservationErrorMessage = error.localizedDescription
            }
        }
    }

    private func reserveSelectedGroup() {
        guard let group = selectedGroup else { return }

        reservationErrorMessage = ""
        reservationSuccessMessage = ""
        isSavingReservation = true

        viewModel.reserveGroup(group, for: displayedPerformance) { result in
            isSavingReservation = false

            switch result {
            case .success(let count):
                reservationSuccessMessage = "Reserved \(count) spot(s) for \(group.name)."
            case .failure(let error):
                reservationErrorMessage = error.localizedDescription
            }
        }
    }

    private func cancelSelectedGroupReservation() {
        guard let group = selectedGroup else { return }

        reservationErrorMessage = ""
        reservationSuccessMessage = ""
        isSavingReservation = true

        viewModel.cancelGroupReservation(group: group, for: displayedPerformance) { result in
            isSavingReservation = false

            switch result {
            case .success:
                reservationSuccessMessage = "Group reservation undone."
            case .failure(let error):
                reservationErrorMessage = error.localizedDescription
            }
        }
    }

    private func saveCompletionComment() {
        commentMessage = ""
        isSavingComment = true

        viewModel.saveComment(for: displayedPerformance, comment: completionComment) { result in
            isSavingComment = false

            switch result {
            case .success:
                commentMessage = "Comment saved."
            case .failure(let error):
                commentMessage = error.localizedDescription
            }
        }
    }

    private func deleteCompletionComment() {
        guard let comment = viewModel.currentUserComment(for: displayedPerformance) else { return }

        commentMessage = ""
        isSavingComment = true

        viewModel.deleteComment(comment) { result in
            isSavingComment = false

            switch result {
            case .success:
                completionComment = ""
                commentMessage = "Comment deleted."
            case .failure(let error):
                commentMessage = error.localizedDescription
            }
        }
    }
}

struct MyReservationsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var workingReservationId: String?
    @State private var message = ""
    @State private var performanceToComplete: Performance?

    var body: some View {
        NavigationView {
            List {
                let userReservations = viewModel.reservationsForCurrentUser()
                let currentReservations = reservations(from: userReservations, isPast: false)
                let pastReservations = reservations(from: userReservations, isPast: true)

                if !message.isEmpty {
                    Text(message)
                        .foregroundColor(message == "Cancellation accepted." ? Brand.primary : Brand.red)
                        .listRowBackground(Brand.surface)
                }

                if userReservations.isEmpty {
                    VStack(alignment: .center, spacing: 10) {
                        Image(systemName: "music.note.list")
                            .font(.largeTitle)
                            .foregroundColor(Brand.gold)
                        Text("No Reservations")
                            .font(.headline)
                            .foregroundColor(Brand.primary)
                        Text("Reserve a spot at an upcoming performance.")
                            .font(.subheadline)
                            .foregroundColor(Brand.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
                } else {
                    if !currentReservations.isEmpty {
                        Section(header: Text("Current Reservations")) {
                            ForEach(currentReservations) { reservation in
                                reservationRow(for: reservation)
                            }
                        }
                    }

                    if !pastReservations.isEmpty {
                        Section(header: Text("Past Events")) {
                            ForEach(pastReservations) { reservation in
                                reservationRow(for: reservation)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("My Spots")
            .sheet(item: $performanceToComplete) { performance in
                CompletePerformanceView(performance: performance)
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }

    private func reservations(from reservations: [Reservation], isPast: Bool) -> [Reservation] {
        reservations.filter { reservation in
            guard let performance = viewModel.performances.first(where: { $0.id == reservation.performanceId }) else {
                return false
            }

            return viewModel.isPastEvent(performance) == isPast
        }
    }

    @ViewBuilder
    private func reservationRow(for reservation: Reservation) -> some View {
        if let performance = viewModel.performances.first(where: { $0.id == reservation.performanceId }) {
            MyReservationRowView(
                performance: performance,
                reservation: reservation,
                isWorking: workingReservationId == reservation.id,
                acceptIndividualCancellation: {
                    acceptIndividualCancellation(reservation, for: performance)
                },
                acceptGroupCancellation: viewModel.groupReservationsForCurrentLeader(on: performance, matching: reservation).isEmpty ? nil : {
                    acceptGroupCancellation(reservation, for: performance)
                },
                completeEvent: viewModel.canCurrentGroupLeaderComplete(performance) && viewModel.needsUpdate(for: performance) ? {
                    performanceToComplete = performance
                } : nil
            )
            .listRowBackground(Brand.surface)
        }
    }

    private func acceptIndividualCancellation(_ reservation: Reservation, for performance: Performance) {
        message = ""
        workingReservationId = reservation.id

        viewModel.acceptCanceledReservation(reservation, for: performance) { result in
            workingReservationId = nil

            switch result {
            case .success:
                message = "Cancellation accepted."
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }

    private func acceptGroupCancellation(_ reservation: Reservation, for performance: Performance) {
        message = ""
        workingReservationId = reservation.id

        viewModel.acceptCanceledGroupReservation(for: performance, matching: reservation) { result in
            workingReservationId = nil

            switch result {
            case .success:
                message = "Cancellation accepted."
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }
}

struct MyReservationRowView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    let performance: Performance
    let reservation: Reservation
    let isWorking: Bool
    let acceptIndividualCancellation: () -> Void
    let acceptGroupCancellation: (() -> Void)?
    let completeEvent: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(performance.title)
                .font(.headline)
                .foregroundColor(Brand.primary)
            Text(viewModel.seniorCenterName(for: performance))
                .foregroundColor(Brand.secondaryText)
            Text(performance.formattedDate)
                .font(.caption)
                .foregroundColor(Brand.secondaryText)
            Text(performance.isCanceled ? "Event canceled" : reservation.status.rawValue)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(performance.isCanceled ? .white : Brand.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(performance.isCanceled ? Brand.red : Brand.softGreen.opacity(0.28))
                .cornerRadius(10)

            if let groupName = reservation.groupName, !groupName.isEmpty {
                Label("Group: \(groupName)", systemImage: "person.3.sequence")
                    .font(.caption)
                    .foregroundColor(Brand.primary)
            }

            if performance.isCanceled {
                Text(performance.cancellationReason ?? "No cancellation reason was provided.")
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)

                Button(action: acceptIndividualCancellation) {
                    Text("Accept Cancellation")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .background(Brand.primaryButton)
                .foregroundColor(.white)
                .cornerRadius(12)
                .disabled(isWorking)

                if let acceptGroupCancellation {
                    Button(action: acceptGroupCancellation) {
                        Text("Accept Group Cancellation")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .background(Brand.red)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                    .disabled(isWorking)
                }
            }

            if let completeEvent {
                Button(action: completeEvent) {
                    Text("Complete Event")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .background(Brand.primaryButton)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
        }
        .padding(.vertical, 6)
    }
}

struct GroupLeaderGroupsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let showsDismissButton: Bool
    @State private var isShowingCreateGroup = false
    @State private var selectedGroupForEdit: MusicGroup?

    init(showsDismissButton: Bool = false) {
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        NavigationView {
            List {
                if !viewModel.groupLoadError.isEmpty {
                    Text(viewModel.groupLoadError)
                        .foregroundColor(Brand.red)
                        .listRowBackground(Brand.surface)
                }

                let visibleGroups = viewModel.groupsVisibleToCurrentUser()

                if visibleGroups.isEmpty {
                    Text(viewModel.currentUser?.isAdmin == true
                         ? "No groups yet. Create a group and choose its group leader."
                         : "You are not a member of a group yet.")
                        .foregroundColor(Brand.secondaryText)
                        .listRowBackground(Brand.surface)
                } else {
                    ForEach(visibleGroups) { group in
                        if viewModel.currentUser?.isAdmin == true {
                            Button {
                                selectedGroupForEdit = group
                            } label: {
                                GroupRowView(group: group, memberNames: viewModel.memberNames(for: group), showsEditArrow: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Edit \(group.name)")
                            .listRowBackground(Brand.surface)
                        } else {
                            GroupRowView(group: group, memberNames: viewModel.memberNames(for: group), showsEditArrow: false)
                                .listRowBackground(Brand.surface)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Groups")
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }

                if viewModel.currentUser?.isAdmin == true {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            isShowingCreateGroup = true
                        } label: {
                            Label("New Group", systemImage: "plus")
                        }
                    }
                }
            }
            .sheet(isPresented: $isShowingCreateGroup) {
                CreateGroupView()
                    .environmentObject(viewModel)
            }
            .sheet(item: $selectedGroupForEdit) { group in
                CreateGroupView(group: group)
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }
}

struct GroupRowView: View {
    let group: MusicGroup
    let memberNames: String
    let showsEditArrow: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(group.name)
                    .font(.headline)
                    .foregroundColor(Brand.primary)

                Text("Leader: \(group.leaderName)")
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)

                Text("\(group.memberIds.count) musician\(group.memberIds.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundColor(Brand.gold)

                Text(memberNames.isEmpty ? "No roster details available." : memberNames)
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
            }

            Spacer()

            if showsEditArrow {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
        }
        .padding(.vertical, 6)
    }
}

struct CreateGroupView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let group: MusicGroup?

    @State private var groupName = ""
    @State private var selectedLeaderId = ""
    @State private var selectedMemberIds: Set<String> = []
    @State private var showValidationError = false
    @State private var isSaving = false
    @State private var errorMessage = ""

    private var selectedLeader: AppUser? {
        viewModel.groupLeaders.first { $0.id == selectedLeaderId }
    }

    init(group: MusicGroup? = nil) {
        self.group = group
        _groupName = State(initialValue: group?.name ?? "")
        _selectedLeaderId = State(initialValue: group?.leaderId ?? "")
        _selectedMemberIds = State(initialValue: Set(group?.memberIds ?? []))
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Group")) {
                    TextField("Group name", text: $groupName)

                    if viewModel.groupLeaders.isEmpty {
                        Text("Mark a musician as a group leader before creating a group.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        Picker("Group Leader", selection: $selectedLeaderId) {
                            ForEach(viewModel.groupLeaders) { leader in
                                Text(leader.name).tag(leader.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: selectedLeaderId) { _, newLeaderId in
                            selectedMemberIds.insert(newLeaderId)
                        }
                    }
                }

                Section(header: Text("Musicians")) {
                    if viewModel.musicians.isEmpty {
                        Text("No musician profiles are available yet.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        ForEach(viewModel.musicians) { musician in
                            let isSelectedLeader = musician.id == selectedLeaderId

                            Button {
                                if !isSelectedLeader {
                                    toggleMember(musician.id)
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(musician.name)
                                            .foregroundColor(Brand.primary)
                                        Text(musician.instrument)
                                            .font(.caption)
                                            .foregroundColor(Brand.secondaryText)
                                    }

                                    Spacer()

                                    if isSelectedLeader {
                                        Text("Leader")
                                            .font(.caption)
                                            .fontWeight(.semibold)
                                            .foregroundColor(Brand.primary)
                                    }

                                    if selectedMemberIds.contains(musician.id) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(Brand.gold)
                                    } else {
                                        Image(systemName: "circle")
                                            .foregroundColor(Brand.muted)
                                    }
                                }
                            }
                        }
                    }
                }

                if showValidationError {
                    Text("Please enter a group name, select a group leader, and include at least one musician.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(
                    title: group == nil ? "Create Group" : "Save Group Changes",
                    isWorking: isSaving,
                    action: saveGroup
                )
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle(group == nil ? "New Group" : "Edit Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
        .onAppear {
            selectFirstLeader()
        }
    }

    private func selectFirstLeader() {
        if selectedLeaderId.isEmpty, let leader = viewModel.groupLeaders.first {
            selectedLeaderId = leader.id
            selectedMemberIds.insert(leader.id)
        }
    }

    private func toggleMember(_ memberId: String) {
        if memberId == selectedLeaderId {
            selectedMemberIds.insert(memberId)
            return
        }

        if selectedMemberIds.contains(memberId) {
            selectedMemberIds.remove(memberId)
        } else {
            selectedMemberIds.insert(memberId)
        }
    }

    private func saveGroup() {
        errorMessage = ""
        showValidationError = false

        let cleanName = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        selectFirstLeader()
        let memberIds = Array(selectedMemberIds)

        guard !cleanName.isEmpty, let selectedLeader, !memberIds.isEmpty else {
            showValidationError = true
            return
        }

        isSaving = true

        let completion: (Result<Void, Error>) -> Void = { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }

        if let group {
            viewModel.updateGroup(
                group: group,
                name: cleanName,
                leader: selectedLeader,
                memberIds: memberIds,
                completion: completion
            )
        } else {
            viewModel.createGroup(
                name: cleanName,
                leader: selectedLeader,
                memberIds: memberIds,
                completion: completion
            )
        }
    }
}

struct ProfileView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var isShowingPasswordSheet = false
    @State private var isUpdatingGroupLeader = false
    @State private var profileErrorMessage = ""

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 20) {
                    if let user = viewModel.currentUser {
                        BrandLogoMark(size: 88)

                        VStack(spacing: 8) {
                            Text(user.name)
                                .font(.title)
                                .fontWeight(.bold)
                                .foregroundColor(Brand.primary)

                            Text(user.email)
                                .foregroundColor(Brand.secondaryText)

                            if user.isMusician {
                                Text("Musician")
                                    .font(.headline)
                                    .foregroundColor(Brand.gold)
                            }

                            if user.isAdmin {
                                Text("Admin")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundColor(Brand.primary)
                            }

                            if user.isGroupLeader {
                                Text("Group Leader")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundColor(Brand.primary)
                            }

                            if user.isMusician && !user.instrument.isEmpty {
                                Text(user.instrument)
                                    .foregroundColor(Brand.secondaryText)
                            }
                        }

                        if user.isAdmin && user.isMusician {
                            VStack(spacing: 12) {
                                Toggle("Group Leader", isOn: Binding(
                                    get: { viewModel.currentUser?.isGroupLeader == true },
                                    set: { updateGroupLeader($0) }
                                ))
                                .tint(Brand.primary)
                                .disabled(isUpdatingGroupLeader)

                                if isUpdatingGroupLeader {
                                    ProgressView()
                                        .tint(Brand.gold)
                                }
                            }
                            .padding()
                            .background(Brand.surface)
                            .cornerRadius(14)
                        }

                        if !profileErrorMessage.isEmpty {
                            Text(profileErrorMessage)
                                .font(.footnote)
                                .foregroundColor(Brand.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Button {
                            isShowingPasswordSheet = true
                        } label: {
                            Text("Change Password")
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Brand.primaryButton)
                                .foregroundColor(.white)
                                .cornerRadius(14)
                        }

                        Button(action: {
                            viewModel.logout()
                        }) {
                            Text("Log Out")
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Brand.red)
                                .foregroundColor(.white)
                                .cornerRadius(14)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Brand.background.ignoresSafeArea())
            .navigationTitle("Profile")
            .sheet(isPresented: $isShowingPasswordSheet) {
                ChangePasswordView()
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }

    private func updateGroupLeader(_ isGroupLeader: Bool) {
        profileErrorMessage = ""
        isUpdatingGroupLeader = true

        viewModel.updateCurrentUserParticipation(
            isMusician: viewModel.currentUser?.isMusician == true,
            isGroupLeader: isGroupLeader
        ) { result in
            isUpdatingGroupLeader = false

            switch result {
            case .success:
                profileErrorMessage = ""
            case .failure(let error):
                profileErrorMessage = error.localizedDescription
            }
        }
    }

}

struct ChangePasswordView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var showValidationError = false
    @State private var isSaving = false
    @State private var errorMessage = ""
    @State private var arePasswordsVisible = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Password")) {
                    if arePasswordsVisible {
                        TextField("Current password", text: $currentPassword)
                            .textContentType(.password)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    } else {
                        SecureField("Current password", text: $currentPassword)
                            .textContentType(.password)
                    }

                    if arePasswordsVisible {
                        TextField("New password", text: $newPassword)
                            .textContentType(.newPassword)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    } else {
                        SecureField("New password", text: $newPassword)
                            .textContentType(.newPassword)
                    }

                    if arePasswordsVisible {
                        TextField("Confirm new password", text: $confirmPassword)
                            .textContentType(.newPassword)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    } else {
                        SecureField("Confirm new password", text: $confirmPassword)
                            .textContentType(.newPassword)
                    }

                    Toggle(isOn: $arePasswordsVisible) {
                        Label("Show passwords", systemImage: arePasswordsVisible ? "eye.slash" : "eye")
                    }
                }

                if showValidationError {
                    Text("Enter your current password and a matching new password of at least 6 characters.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Update Password", isWorking: isSaving, action: updatePassword)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
    }

    private func updatePassword() {
        errorMessage = ""
        showValidationError = false

        guard !currentPassword.isEmpty,
              newPassword.count >= 6,
              newPassword == confirmPassword
        else {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.updatePassword(currentPassword: currentPassword, newPassword: newPassword) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Admin Views

struct AdminTabView: View {
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        TabView {
            AdminHomeView()
                .tabItem {
                    Label("Admin", systemImage: "square.grid.2x2")
                }

            if viewModel.currentUser?.isMusician == true {
                PerformanceListView()
                    .tabItem {
                        Label("Reserve", systemImage: "person.3.fill")
                    }

                MyReservationsView()
                    .tabItem {
                        Label("My Spots", systemImage: "checkmark.circle")
                    }
            }

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }
        }
    }
}

private enum AdminFeature: String, Identifiable {
    case events
    case users
    case centers
    case groups

    var id: String { rawValue }
}

struct AdminHomeView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var selectedFeature: AdminFeature?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 24)

                    BrandLogoMark(size: 76)

                    Text("Admin")
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundColor(Brand.primary)

                    VStack(spacing: 12) {
                        AdminFeatureButton(
                            title: "Events",
                            detail: "\(viewModel.managedPerformances.count) event\(viewModel.managedPerformances.count == 1 ? "" : "s")",
                            icon: "calendar.badge.plus"
                        ) {
                            selectedFeature = .events
                        }

                        AdminFeatureButton(
                            title: "Users",
                            detail: "\(viewModel.sortedUsers.count) user\(viewModel.sortedUsers.count == 1 ? "" : "s")",
                            icon: "person.2"
                        ) {
                            selectedFeature = .users
                        }

                        AdminFeatureButton(
                            title: "Senior Centers",
                            detail: "\(viewModel.seniorCenters.count) center\(viewModel.seniorCenters.count == 1 ? "" : "s")",
                            icon: "building.2"
                        ) {
                            selectedFeature = .centers
                        }

                        AdminFeatureButton(
                            title: "Groups",
                            detail: "\(viewModel.groups.count) group\(viewModel.groups.count == 1 ? "" : "s")",
                            icon: "person.3.sequence"
                        ) {
                            selectedFeature = .groups
                        }
                    }
                    .frame(maxWidth: 440)

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity, minHeight: 620)
                .padding()
            }
            .background(Brand.background.ignoresSafeArea())
            .navigationTitle("Administration")
            .fullScreenCover(item: $selectedFeature) { feature in
                switch feature {
                case .events:
                    AdminPerformanceListView(showsDismissButton: true)
                        .environmentObject(viewModel)
                case .users:
                    AdminUserListView(showsDismissButton: true)
                        .environmentObject(viewModel)
                case .centers:
                    AdminSeniorCenterListView(showsDismissButton: true)
                        .environmentObject(viewModel)
                case .groups:
                    GroupLeaderGroupsView(showsDismissButton: true)
                        .environmentObject(viewModel)
                }
            }
        }
        .tint(Brand.primary)
        .navigationViewStyle(.stack)
    }
}

struct AdminFeatureButton: View {
    let title: String
    let detail: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 38, height: 38)
                    .foregroundColor(.white)
                    .background(Brand.primaryButton)
                    .cornerRadius(8)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(Brand.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Brand.muted)
            }
            .padding(14)
            .background(Brand.surface)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Brand.primary.opacity(0.12), lineWidth: 1)
            }
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }
}

struct AdminUserListView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let showsDismissButton: Bool
    @State private var isShowingCreateUser = false
    @State private var selectedUser: AppUser?

    init(showsDismissButton: Bool = false) {
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        NavigationView {
            List {
                if !viewModel.userLoadError.isEmpty {
                    Text(viewModel.userLoadError)
                        .foregroundColor(Brand.red)
                        .listRowBackground(Brand.surface)
                }

                if viewModel.sortedUsers.isEmpty {
                    Text("No user profiles are available yet.")
                        .foregroundColor(Brand.secondaryText)
                        .listRowBackground(Brand.surface)
                } else {
                    ForEach(viewModel.sortedUsers) { user in
                        Button {
                            selectedUser = user
                        } label: {
                            AdminUserRowView(
                                user: user,
                                isCurrentUser: user.id == viewModel.currentUser?.id
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Brand.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Users")
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        isShowingCreateUser = true
                    } label: {
                        Label("New User", systemImage: "person.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $isShowingCreateUser) {
                CreateUserProfileView()
                    .environmentObject(viewModel)
            }
            .sheet(item: $selectedUser) { user in
                EditUserAccessView(user: user)
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }
}

struct AdminUserRowView: View {
    let user: AppUser
    let isCurrentUser: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: user.isDisabled ? "person.crop.circle.badge.xmark" : (user.isAdmin ? "person.crop.circle.badge.checkmark" : "music.note"))
                .font(.title3)
                .foregroundColor(user.isDisabled ? Brand.muted : (user.isAdmin ? Brand.primary : Brand.gold))
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(user.name)
                        .font(.headline)
                        .foregroundColor(Brand.primary)

                    if isCurrentUser {
                        Text("You")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Brand.primary)
                            .cornerRadius(8)
                    }
                }

                Text(user.email)
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)

                HStack(spacing: 8) {
                    if user.isDisabled {
                        Text("Disabled")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Brand.red)
                            .cornerRadius(9)
                    }

                    if user.isMusician {
                        Text("Musician")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(Brand.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Brand.gold.opacity(0.2))
                            .cornerRadius(9)
                    }

                    if user.isAdmin {
                        Text("Admin")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Brand.primary)
                            .cornerRadius(9)
                    }

                    if user.isGroupLeader {
                        Text("Group Leader")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(Brand.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Brand.softGreen.opacity(0.35))
                            .cornerRadius(9)
                    }

                    if user.isMusician && !user.instrument.isEmpty {
                        Text(user.instrument)
                            .font(.caption)
                            .foregroundColor(Brand.secondaryText)
                    }
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 6)
        .opacity(user.isDisabled ? 0.68 : 1)
    }
}

struct AdminSeniorCenterListView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let showsDismissButton: Bool
    @State private var isShowingNewCenter = false
    @State private var selectedCenter: SeniorCenter?

    init(showsDismissButton: Bool = false) {
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        NavigationView {
            List {
                if !viewModel.seniorCenterLoadError.isEmpty {
                    Text(viewModel.seniorCenterLoadError)
                        .foregroundColor(Brand.red)
                        .listRowBackground(Brand.surface)
                }

                if viewModel.seniorCenters.isEmpty {
                    Text("No senior centers yet. Add a center before creating an event.")
                        .foregroundColor(Brand.secondaryText)
                        .listRowBackground(Brand.surface)
                } else {
                    ForEach(viewModel.seniorCenters) { center in
                        Button {
                            selectedCenter = center
                        } label: {
                            SeniorCenterRowView(center: center)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit \(center.name)")
                        .listRowBackground(Brand.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Centers")
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        isShowingNewCenter = true
                    } label: {
                        Label("New Center", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $isShowingNewCenter) {
                SeniorCenterEditorView()
                    .environmentObject(viewModel)
            }
            .sheet(item: $selectedCenter) { center in
                SeniorCenterDetailView(center: center)
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }
}

struct SeniorCenterRowView: View {
    let center: SeniorCenter

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(center.name)
                    .font(.headline)
                    .foregroundColor(Brand.primary)
                Text(center.location)
                    .foregroundColor(Brand.secondaryText)
                if !center.contactName.isEmpty {
                    Text(center.contactName)
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }
                Text(center.contactEmails.joined(separator: ", "))
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
                if let maxMusicians = center.maxMusicians {
                    Text("Max musicians: \(maxMusicians)")
                        .font(.caption)
                        .foregroundColor(Brand.gold)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 4)
    }
}

struct SeniorCenterEventRowView: View {
    let performance: Performance

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(performance.title)
                .font(.headline)
                .foregroundColor(Brand.primary)

            Label(performance.formattedDate, systemImage: "clock")
                .font(.caption)
                .foregroundColor(Brand.secondaryText)

            Text(performance.status.rawValue)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(statusForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(statusBackground)
                .cornerRadius(10)
        }
        .padding(.vertical, 4)
    }

    private var statusForeground: Color {
        switch performance.status {
        case .scheduled:
            return Brand.primary
        case .canceled, .completed:
            return .white
        }
    }

    private var statusBackground: Color {
        switch performance.status {
        case .scheduled:
            return Brand.gold.opacity(0.18)
        case .canceled:
            return Brand.red
        case .completed:
            return Brand.softGreen
        }
    }
}

struct SeniorCenterDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let center: SeniorCenter

    @State private var isShowingEditCenter = false
    @State private var emailMessage = ""

    private var displayedCenter: SeniorCenter {
        viewModel.seniorCenters.first { $0.id == center.id } ?? center
    }

    private var upcomingEvents: [Performance] {
        viewModel.performances
            .filter { $0.seniorCenterId == displayedCenter.id && !viewModel.isPastEvent($0) }
            .sorted { $0.date < $1.date }
    }

    private var pastEvents: [Performance] {
        viewModel.performances
            .filter { $0.seniorCenterId == displayedCenter.id && viewModel.isPastEvent($0) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("Center")) {
                    Text(displayedCenter.name)
                        .font(.headline)
                        .foregroundColor(Brand.primary)
                    Text(displayedCenter.location)
                        .foregroundColor(Brand.secondaryText)

                    if !displayedCenter.contactName.isEmpty {
                        Label(displayedCenter.contactName, systemImage: "person")
                            .foregroundColor(Brand.secondaryText)
                    }

                    ForEach(displayedCenter.contactEmails, id: \.self) { email in
                        Text(email)
                            .foregroundColor(Brand.secondaryText)
                    }

                    if !displayedCenter.contactPhone.isEmpty {
                        Text(displayedCenter.contactPhone)
                            .foregroundColor(Brand.secondaryText)
                    }

                    if let maxMusicians = displayedCenter.maxMusicians {
                        Text("Max musicians: \(maxMusicians)")
                            .foregroundColor(Brand.gold)
                    }

                    if !displayedCenter.comments.isEmpty {
                        Text(displayedCenter.comments)
                            .foregroundColor(Brand.secondaryText)
                    }
                }

                Section(header: Text("Email")) {
                    Button {
                        composePerformanceRequestEmail()
                    } label: {
                        Label("Request Performance Email", systemImage: "envelope")
                    }

                    if !emailMessage.isEmpty {
                        Text(emailMessage)
                            .foregroundColor(Brand.red)
                    }
                }

                Section(header: Text("Upcoming Events")) {
                    if upcomingEvents.isEmpty {
                        Text("No upcoming events for this center.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        ForEach(upcomingEvents) { performance in
                            SeniorCenterEventRowView(performance: performance)
                        }
                    }
                }

                Section(header: Text("Past Events")) {
                    if pastEvents.isEmpty {
                        Text("No past events for this center.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        ForEach(pastEvents) { performance in
                            SeniorCenterEventRowView(performance: performance)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Center Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Edit") {
                        isShowingEditCenter = true
                    }
                }
            }
            .sheet(isPresented: $isShowingEditCenter) {
                SeniorCenterEditorView(center: displayedCenter)
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }

    private func composePerformanceRequestEmail() {
        emailMessage = ""

        do {
            let url = try viewModel.performanceRequestEmailURL(for: displayedCenter)
            UIApplication.shared.open(url) { success in
                if !success {
                    emailMessage = AppError.emailComposeUnavailable.localizedDescription
                }
            }
        } catch {
            emailMessage = error.localizedDescription
        }
    }
}

final class SeniorCenterSearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    @Published var errorMessage = ""

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address]
    }

    func updateQuery(_ query: String) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedQuery.count >= 3 else {
            results = []
            errorMessage = ""
            completer.queryFragment = ""
            return
        }

        completer.queryFragment = trimmedQuery
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = Array(completer.results.prefix(5))
        errorMessage = ""
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
        errorMessage = error.localizedDescription
    }

    func resolve(
        _ completion: MKLocalSearchCompletion,
        completionHandler: @escaping (String, String) -> Void
    ) {
        let request = MKLocalSearch.Request(completion: completion)
        let search = MKLocalSearch(request: request)

        search.start { response, _ in
            guard let item = response?.mapItems.first else {
                completionHandler(completion.title, completion.subtitle)
                return
            }

            completionHandler(
                item.name ?? completion.title,
                Self.formattedAddress(from: item.placemark, fallback: completion.subtitle)
            )
        }
    }

    private static func formattedAddress(from placemark: MKPlacemark, fallback: String) -> String {
        var addressParts: [String] = []

        let street = [placemark.subThoroughfare, placemark.thoroughfare]
            .compactMap { $0 }
            .joined(separator: " ")

        if !street.isEmpty {
            addressParts.append(street)
        }

        let cityStateZip = [placemark.locality, placemark.administrativeArea, placemark.postalCode]
            .compactMap { $0 }
            .joined(separator: ", ")

        if !cityStateZip.isEmpty {
            addressParts.append(cityStateZip)
        }

        if let country = placemark.country, !country.isEmpty {
            addressParts.append(country)
        }

        return addressParts.isEmpty ? fallback : addressParts.joined(separator: "\n")
    }
}

struct SeniorCenterEditorView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var centerSearch = SeniorCenterSearchModel()

    let center: SeniorCenter?

    @State private var name: String
    @State private var location: String
    @State private var contactName: String
    @State private var contactEmailsText: String
    @State private var contactPhone: String
    @State private var comments: String
    @State private var hasMaxMusicians: Bool
    @State private var maxMusicians: Int
    @State private var isSaving = false
    @State private var isShowingDeleteConfirmation = false
    @State private var showValidationError = false
    @State private var errorMessage = ""
    @State private var isShowingCenterSuggestions = false
    @State private var isApplyingSearchResult = false

    init(center: SeniorCenter? = nil) {
        self.center = center
        _name = State(initialValue: center?.name ?? "")
        _location = State(initialValue: center?.location ?? "")
        _contactName = State(initialValue: center?.contactName ?? "")
        _contactEmailsText = State(initialValue: center?.contactEmails.joined(separator: "\n") ?? "")
        _contactPhone = State(initialValue: center?.contactPhone ?? "")
        _comments = State(initialValue: center?.comments ?? "")
        _hasMaxMusicians = State(initialValue: center?.maxMusicians != nil)
        _maxMusicians = State(initialValue: center?.maxMusicians ?? 4)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Center")) {
                    TextField("Name", text: $name)
                        .onChange(of: name) { _, newValue in
                            guard !isApplyingSearchResult else { return }

                            isShowingCenterSuggestions = true
                            centerSearch.updateQuery(newValue)
                        }

                    if isShowingCenterSuggestions && !centerSearch.results.isEmpty {
                        ForEach(Array(centerSearch.results.enumerated()), id: \.offset) { _, result in
                            Button {
                                selectSearchResult(result)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(result.title)
                                        .foregroundColor(Brand.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle)
                                            .font(.caption)
                                            .foregroundColor(Brand.secondaryText)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if isShowingCenterSuggestions && !centerSearch.errorMessage.isEmpty {
                        Text(centerSearch.errorMessage)
                            .font(.caption)
                            .foregroundColor(Brand.red)
                    }

                    TextField("Location", text: $location)
                    TextField("Contact name (optional)", text: $contactName)
                        .textContentType(.name)
                    TextField("Contact email addresses", text: $contactEmailsText, axis: .vertical)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)
                        .lineLimit(2...5)
                    TextField("Contact phone (optional)", text: $contactPhone)
                        .textContentType(.telephoneNumber)
                        .keyboardType(.phonePad)
                }

                Section(header: Text("Event Defaults")) {
                    Toggle("Set max musicians", isOn: $hasMaxMusicians)
                        .tint(Brand.primary)

                    if hasMaxMusicians {
                        Stepper("Max musicians: \(maxMusicians)", value: $maxMusicians, in: 1...20)
                    }

                    TextField("Comments copied into event notes (optional)", text: $comments, axis: .vertical)
                        .lineLimit(3...6)
                }

                if showValidationError {
                    Text("Please enter the center name, location, and at least one contact email.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(
                    title: center == nil ? "Create Center" : "Save Center",
                    isWorking: isSaving,
                    action: saveCenter
                )

                if center != nil {
                    DestructiveActionButton(title: "Delete Center", isWorking: isSaving) {
                        isShowingDeleteConfirmation = true
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle(center == nil ? "New Center" : "Edit Center")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .alert("Delete Center?", isPresented: $isShowingDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    deleteCenter()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Existing events will keep their saved center details.")
            }
        }
        .tint(Brand.primary)
    }

    private func selectSearchResult(_ result: MKLocalSearchCompletion) {
        isShowingCenterSuggestions = false

        centerSearch.resolve(result) { resolvedName, resolvedAddress in
            isApplyingSearchResult = true
            name = resolvedName
            location = resolvedAddress
            centerSearch.updateQuery("")
            isShowingCenterSuggestions = false

            DispatchQueue.main.async {
                isApplyingSearchResult = false
            }
        }
    }

    private func saveCenter() {
        showValidationError = false
        errorMessage = ""

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContactName = contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmails = parsedContactEmails
        let cleanPhone = contactPhone.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanComments = comments.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanName.isEmpty, !cleanLocation.isEmpty, !cleanEmails.isEmpty else {
            showValidationError = true
            return
        }

        isSaving = true
        let resultHandler: (Result<Void, Error>) -> Void = { result in
            isSaving = false
            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }

        if let center {
            viewModel.updateSeniorCenter(
                id: center.id,
                name: cleanName,
                location: cleanLocation,
                contactName: cleanContactName,
                contactEmails: cleanEmails,
                contactPhone: cleanPhone,
                comments: cleanComments,
                maxMusicians: hasMaxMusicians ? maxMusicians : nil,
                completion: resultHandler
            )
        } else {
            viewModel.createSeniorCenter(
                name: cleanName,
                location: cleanLocation,
                contactName: cleanContactName,
                contactEmails: cleanEmails,
                contactPhone: cleanPhone,
                comments: cleanComments,
                maxMusicians: hasMaxMusicians ? maxMusicians : nil,
                completion: resultHandler
            )
        }
    }

    private var parsedContactEmails: [String] {
        contactEmailsText
            .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func deleteCenter() {
        guard let center else { return }

        isSaving = true
        viewModel.deleteSeniorCenter(center) { result in
            isSaving = false
            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct CreateUserProfileView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var email = ""
    @State private var temporaryPassword = ""
    @State private var isAdmin = false
    @State private var isMusician = true
    @State private var instrument = ""
    @State private var isGroupLeader = false
    @State private var isSaving = false
    @State private var showValidationError = false
    @State private var errorMessage = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Profile")) {
                    TextField("Full name", text: $name)
                        .textContentType(.name)

                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)

                    SecureField("Temporary password", text: $temporaryPassword)
                        .textContentType(.newPassword)
                }

                Section(header: Text("Access")) {
                    Toggle("Admin", isOn: $isAdmin)
                        .tint(Brand.primary)

                    Toggle("Musician", isOn: $isMusician)
                        .tint(Brand.primary)
                        .onChange(of: isMusician) { _, newValue in
                            if !newValue {
                                isGroupLeader = false
                            }
                        }

                    if isMusician {
                        TextField("Instrument", text: $instrument)
                    }

                    Toggle("Group Leader", isOn: $isGroupLeader)
                        .tint(Brand.primary)
                        .disabled(!isMusician)
                }

                if showValidationError {
                    Text("Enter the required profile fields. A musician needs an instrument and only a musician can be a group leader.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Create User", isWorking: isSaving, action: createUser)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("New User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
    }

    private func createUser() {
        errorMessage = ""
        showValidationError = false

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstrument = instrument.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTemporaryPassword = temporaryPassword.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanName.isEmpty, !cleanEmail.isEmpty, cleanTemporaryPassword.count >= 6 else {
            showValidationError = true
            return
        }

        if (!isAdmin && !isMusician) || (isMusician && cleanInstrument.isEmpty) || (isGroupLeader && !isMusician) {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.createUserProfile(
            name: cleanName,
            email: cleanEmail,
            temporaryPassword: cleanTemporaryPassword,
            isAdmin: isAdmin,
            isMusician: isMusician,
            instrument: cleanInstrument,
            isGroupLeader: isGroupLeader
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct EditUserAccessView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let user: AppUser

    @State private var isAdmin: Bool
    @State private var isMusician: Bool
    @State private var instrument: String
    @State private var isGroupLeader: Bool
    @State private var isSaving = false
    @State private var isShowingDeleteConfirmation = false
    @State private var showValidationError = false
    @State private var errorMessage = ""

    init(user: AppUser) {
        self.user = user
        _isAdmin = State(initialValue: user.isAdmin)
        _isMusician = State(initialValue: user.isMusician)
        _instrument = State(initialValue: user.instrument)
        _isGroupLeader = State(initialValue: user.isGroupLeader)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Profile")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(user.name)
                            .font(.headline)
                            .foregroundColor(Brand.primary)

                        Text(user.email)
                            .font(.caption)
                            .foregroundColor(Brand.secondaryText)
                    }
                }

                Section(header: Text("Status")) {
                    HStack {
                        Text("Account")
                        Spacer()
                        Text(user.isDisabled ? "Disabled" : "Active")
                            .foregroundColor(user.isDisabled ? Brand.red : Brand.primary)
                    }

                    Button(user.isDisabled ? "Enable User" : "Disable User") {
                        setDisabled(!user.isDisabled)
                    }
                    .disabled(isSaving)

                    Button("Delete User", role: .destructive) {
                        isShowingDeleteConfirmation = true
                    }
                    .disabled(isSaving)

                    if !user.isDisabled {
                        Text("Disabling or deleting removes this user from groups and cancels affected active reservations. Groups led by this user are removed.")
                            .font(.caption)
                            .foregroundColor(Brand.secondaryText)
                    }
                }

                Section(header: Text("Access")) {
                    Toggle("Admin", isOn: $isAdmin)
                        .tint(Brand.primary)

                    Toggle("Musician", isOn: $isMusician)
                        .tint(Brand.primary)
                        .onChange(of: isMusician) { _, newValue in
                            if !newValue {
                                isGroupLeader = false
                            }
                        }

                    if isMusician {
                        TextField("Instrument", text: $instrument)
                    }

                    Toggle("Group Leader", isOn: $isGroupLeader)
                        .tint(Brand.primary)
                        .disabled(!isMusician)
                }

                if showValidationError {
                    Text("A user must be an admin or musician. A musician needs an instrument and only a musician can be a group leader.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Save User Access", isWorking: isSaving, action: saveAccess)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Edit User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .alert("Delete User?", isPresented: $isShowingDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    deleteUser()
                }

                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This removes the user's profile, removes them from groups, and cancels affected active reservations. Groups they lead are removed.")
            }
        }
        .tint(Brand.primary)
    }

    private func saveAccess() {
        errorMessage = ""
        showValidationError = false

        let cleanInstrument = instrument.trimmingCharacters(in: .whitespacesAndNewlines)

        if (!isAdmin && !isMusician) || (isMusician && cleanInstrument.isEmpty) || (isGroupLeader && !isMusician) {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.updateUserAccess(
            user: user,
            isAdmin: isAdmin,
            isMusician: isMusician,
            instrument: cleanInstrument,
            isGroupLeader: isGroupLeader
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func setDisabled(_ disabled: Bool) {
        errorMessage = ""
        showValidationError = false
        isSaving = true

        viewModel.setUserDisabled(user: user, isDisabled: disabled) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deleteUser() {
        errorMessage = ""
        showValidationError = false
        isSaving = true

        viewModel.deleteUserProfile(user: user) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct AdminPerformanceListView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let showsDismissButton: Bool
    @State private var isShowingCreateEvent = false

    init(showsDismissButton: Bool = false) {
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        NavigationView {
            List {
                if !viewModel.performanceLoadError.isEmpty {
                    Text(viewModel.performanceLoadError)
                        .foregroundColor(Brand.red)
                        .listRowBackground(Brand.surface)
                }

                if viewModel.managedCurrentPerformances.isEmpty && viewModel.managedPastPerformances.isEmpty {
                    Text("No events yet. Use the plus button to create the first event.")
                        .foregroundColor(Brand.secondaryText)
                        .listRowBackground(Brand.surface)
                } else {
                    if !viewModel.managedCurrentPerformances.isEmpty {
                        Section(header: Text("Scheduled and Canceled Events")) {
                            ForEach(viewModel.managedCurrentPerformances) { performance in
                                NavigationLink(destination: AdminPerformanceDetailView(performance: performance)) {
                                    PerformanceRowView(performance: performance)
                                }
                                .listRowBackground(Brand.surface)
                            }
                        }
                    }

                    if !viewModel.managedPastPerformances.isEmpty {
                        Section(header: Text("Past Events")) {
                            ForEach(viewModel.managedPastPerformances) { performance in
                                NavigationLink(destination: AdminPerformanceDetailView(performance: performance)) {
                                    PerformanceRowView(performance: performance)
                                }
                                .listRowBackground(Brand.surface)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Manage Events")
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        isShowingCreateEvent = true
                    } label: {
                        Label("New Event", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $isShowingCreateEvent) {
                CreatePerformanceView()
                    .environmentObject(viewModel)
            }
        }
        .tint(Brand.primary)
    }
}

struct AdminPerformanceDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let performance: Performance

    @State private var isShowingEditSheet = false
    @State private var isShowingCancelSheet = false
    @State private var isShowingCompleteSheet = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isDeletingEvent = false
    @State private var isPreparingCalendarEvent = false
    @State private var calendarEventDraft: CalendarEventDraft?
    @State private var calendarMessage = ""
    @State private var emailMessage = ""
    @State private var deleteErrorMessage = ""
    @State private var selectedProxyLeaderId = ""
    @State private var selectedProxyGroupId = ""
    @State private var selectedExistingProxyGroupId = ""
    @State private var proxyReservationMessage = ""
    @State private var isSavingProxyReservation = false
    @State private var isEditingGroupAssignment = false

    private var displayedPerformance: Performance {
        viewModel.performances.first(where: { $0.id == performance.id }) ?? performance
    }

    private var proxyGroupLeaders: [AppUser] {
        let leaderIds = Set(viewModel.groups.map { $0.leaderProfileId ?? $0.leaderId })
        return viewModel.groupLeaders.filter { leaderIds.contains($0.id) }
    }

    private var proxyGroupsForSelectedLeader: [MusicGroup] {
        let leaderId = selectedProxyLeaderId
        return viewModel.groups
            .filter { ($0.leaderProfileId ?? $0.leaderId) == leaderId }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedProxyGroup: MusicGroup? {
        proxyGroupsForSelectedLeader.first { $0.id == selectedProxyGroupId } ?? proxyGroupsForSelectedLeader.first
    }

    private func reservedProxyGroups(for performance: Performance) -> [MusicGroup] {
        let reservedGroupIds = Set(
            viewModel.activeReservations(for: performance)
                .compactMap(\.groupId)
        )

        return viewModel.groups
            .filter { reservedGroupIds.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func selectedExistingProxyGroup(for performance: Performance) -> MusicGroup? {
        let groups = reservedProxyGroups(for: performance)
        return groups.first { $0.id == selectedExistingProxyGroupId } ?? groups.first
    }

    private var groupAssignmentMessageColor: Color {
        proxyReservationMessage.hasPrefix("Assigned") ||
            proxyReservationMessage.hasPrefix("Removed") ||
            proxyReservationMessage.hasPrefix("Updated") ||
            proxyReservationMessage.hasPrefix("Reserved")
            ? Brand.primary
            : Brand.red
    }

    var body: some View {
        let performance = displayedPerformance
        let isPastEvent = viewModel.isPastEvent(performance)
        let canDeleteEvent = viewModel.canDeletePerformance(performance)

        List {
            Section(header: Text("Event")) {
                Text(performance.title)
                Text(viewModel.seniorCenterName(for: performance))
                Text(performance.formattedDate)
                Text(viewModel.seniorCenterLocation(for: performance))
            }

            Section(header: Text("Status")) {
                Text(viewModel.adminStatusText(for: performance))
                    .foregroundColor(performance.isCanceled || viewModel.needsUpdate(for: performance) ? Brand.red : Brand.primary)

                if performance.isCanceled {
                    Text(performance.cancellationReason ?? "No cancellation reason was provided.")
                        .foregroundColor(Brand.secondaryText)
                }

                if performance.isCompleted {
                    Text(performance.completionUpdate)
                        .foregroundColor(Brand.secondaryText)

                    Text("Completed by \(performance.completedByName ?? "Unknown")")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)

                    Text("Attended: \(viewModel.attendanceNameList(for: performance))")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)

                    Text("Testing cleanup is available for completed events. Deleting removes the event, reservations, and event comments.")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                if performance.isCanceled {
                    Text("Testing cleanup is available for canceled events. Deleting removes the event, reservations, and event comments.")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                if viewModel.needsUpdate(for: performance) {
                    Text("This event date has passed. Cancel it or collect event comments as needed.")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                if viewModel.hasActiveReservationRecords(for: performance) {
                    Text("This event has musician signups, so it can only be canceled.")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                if isPastEvent && !performance.isCanceled {
                    Text("Past events cannot be deleted.")
                        .font(.caption)
                        .foregroundColor(Brand.secondaryText)
                }

                if !deleteErrorMessage.isEmpty {
                    Text(deleteErrorMessage)
                        .foregroundColor(Brand.red)
                }
            }

            if performance.status == .scheduled && !isPastEvent {
                Section(header: Text("Group Leader")) {
                    let existingGroups = reservedProxyGroups(for: performance)
                    let existingGroup = selectedExistingProxyGroup(for: performance)

                    if !existingGroups.isEmpty {
                        if existingGroups.count > 1 {
                            Picker("Assigned Group", selection: $selectedExistingProxyGroupId) {
                                ForEach(existingGroups) { group in
                                    Text("\(group.name) - \(group.leaderName)").tag(group.id)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        if let existingGroup {
                            let existingCount = viewModel.activeReservations(for: performance, group: existingGroup).count

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Assigned")
                                    .font(.caption)
                                    .foregroundColor(Brand.secondaryText)
                                Text(existingGroup.leaderName)
                                    .foregroundColor(Brand.primary)
                                Text("Group: \(existingGroup.name)")
                                    .font(.caption)
                                    .foregroundColor(Brand.secondaryText)
                                Text("\(existingCount) spot(s) reserved.")
                                    .font(.caption)
                                    .foregroundColor(Brand.secondaryText)
                            }

                            Button {
                                isEditingGroupAssignment.toggle()
                                proxyReservationMessage = ""
                            } label: {
                                Label("Edit Group Leader", systemImage: "pencil")
                            }
                            .disabled(isSavingProxyReservation)

                            Button(role: .destructive) {
                                removeProxyGroup(existingGroup, from: performance)
                            } label: {
                                Label("Remove Group Leader", systemImage: "xmark.circle")
                            }
                            .disabled(isSavingProxyReservation)
                        }
                    } else {
                        Text("No group leader assigned.")
                            .foregroundColor(Brand.secondaryText)

                        Button {
                            isEditingGroupAssignment = true
                            proxyReservationMessage = ""
                        } label: {
                            Label("Edit Group Leader", systemImage: "pencil")
                        }
                        .disabled(isSavingProxyReservation)
                    }

                    if isEditingGroupAssignment {
                        if proxyGroupLeaders.isEmpty {
                            Text("No group leaders with groups are available.")
                                .foregroundColor(Brand.secondaryText)
                        } else {
                            Picker("Group Leader", selection: $selectedProxyLeaderId) {
                                ForEach(proxyGroupLeaders) { leader in
                                    Text(leader.name).tag(leader.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .onChange(of: selectedProxyLeaderId) { _, _ in
                                selectedProxyGroupId = proxyGroupsForSelectedLeader.first?.id ?? ""
                                proxyReservationMessage = ""
                            }

                            Picker("Group", selection: $selectedProxyGroupId) {
                                ForEach(proxyGroupsForSelectedLeader) { group in
                                    Text(group.name).tag(group.id)
                                }
                            }
                            .pickerStyle(.menu)

                            if let group = selectedProxyGroup {
                                let groupReservations = viewModel.activeReservations(for: performance, group: group)

                                if groupReservations.isEmpty {
                                    Text("Assigning \(group.leaderName) will reserve up to \(min(group.memberIds.count, viewModel.spotsLeft(for: performance))) spot(s) for \(group.name).")
                                        .font(.caption)
                                        .foregroundColor(Brand.secondaryText)
                                } else {
                                    Text("\(groupReservations.count) spot(s) already reserved for \(group.name).")
                                        .font(.caption)
                                        .foregroundColor(Brand.secondaryText)
                                }

                                Button {
                                    saveGroupAssignment(performance)
                                } label: {
                                    Label(
                                        isSavingProxyReservation ? "Saving..." : (existingGroup == nil ? "Assign Group Leader" : "Save Group Leader"),
                                        systemImage: "person.3.sequence"
                                    )
                                }
                                .disabled(
                                    isSavingProxyReservation ||
                                    (existingGroup == nil && viewModel.spotsLeft(for: performance) == 0) ||
                                    existingGroup?.id == group.id
                                )
                            }
                        }
                    }

                    if !proxyReservationMessage.isEmpty {
                        Text(proxyReservationMessage)
                            .font(.caption)
                            .foregroundColor(groupAssignmentMessageColor)
                    }
                }
            }

            Section(header: Text("Confirmed Musicians")) {
                let confirmed = viewModel.confirmedReservations(for: performance)

                if confirmed.isEmpty {
                    Text("No confirmed musicians yet.")
                        .foregroundColor(Brand.secondaryText)
                } else {
                    ForEach(confirmed) { reservation in
                        MusicianSignupRow(reservation: reservation)
                    }
                }
            }

            Section(header: Text("Waitlist")) {
                let waitlisted = viewModel.waitlistedReservations(for: performance)

                if waitlisted.isEmpty {
                    Text("No waitlisted musicians.")
                        .foregroundColor(Brand.secondaryText)
                } else {
                    ForEach(waitlisted) { reservation in
                        MusicianSignupRow(reservation: reservation)
                    }
                }
            }

            if performance.isCompleted {
                Section(header: Text("Not Attended")) {
                    let notAttended = viewModel.notAttendedReservations(for: performance)

                    if notAttended.isEmpty {
                        Text("No musicians were marked not attended.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        ForEach(notAttended) { reservation in
                            MusicianSignupRow(reservation: reservation)
                        }
                    }
                }
            }

            Section(header: Text("Event Comments")) {
                let comments = viewModel.comments(for: performance)

                if comments.isEmpty {
                    Text("No comments posted yet.")
                        .foregroundColor(Brand.secondaryText)
                } else {
                    ForEach(comments) { comment in
                        EventCommentRow(comment: comment)
                    }
                }
            }

            if !performance.isCanceled {
                Section(header: Text("Calendar")) {
                    Button {
                        addToCalendar(performance)
                    } label: {
                        Label(
                            isPreparingCalendarEvent ? "Preparing Calendar Event..." : "Add to Calendar",
                            systemImage: "calendar.badge.plus"
                        )
                    }
                    .disabled(isPreparingCalendarEvent)

                    if !calendarMessage.isEmpty {
                        Text(calendarMessage)
                            .font(.caption)
                            .foregroundColor(calendarMessage.hasPrefix("Calendar event added") ? Brand.primary : Brand.red)
                    }
                }
            }

            if performance.status == .scheduled && !isPastEvent {
                Section(header: Text("Reminder Email")) {
                    Button {
                        composeReminderEmail(performance)
                    } label: {
                        Label("Compose Reminder Email", systemImage: "envelope")
                    }

                    if !emailMessage.isEmpty {
                        Text(emailMessage)
                            .font(.caption)
                            .foregroundColor(Brand.red)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.background)
        .navigationTitle("Signups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("Edit Event") {
                    isShowingEditSheet = true
                }
                .disabled(performance.isCanceled || performance.isCompleted)

                Button("Cancel Event") {
                    isShowingCancelSheet = true
                }
                .disabled(performance.isCanceled || performance.isCompleted)

                if viewModel.canCurrentUserComplete(performance) {
                    Button("Complete Event") {
                        isShowingCompleteSheet = true
                    }
                }

                if canDeleteEvent || performance.isCompleted || performance.isCanceled {
                    Button("Delete Event", role: .destructive) {
                        isShowingDeleteConfirmation = true
                    }
                    .disabled(isDeletingEvent)
                }
            }
        }
        .alert("Delete Event?", isPresented: $isShowingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                deleteEvent(performance)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            if performance.isCompleted || performance.isCanceled {
                Text("Are you sure? This permanently removes the \(performance.isCompleted ? "completed" : "canceled") event, all reservations, all event comments, and the performance record. This testing cleanup cannot be undone.")
            } else {
                Text("This permanently removes the event. This is only allowed for future events with no musician signups.")
            }
        }
        .sheet(isPresented: $isShowingEditSheet) {
            EditPerformanceView(performance: performance)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $isShowingCancelSheet) {
            CancelPerformanceView(performance: performance)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $isShowingCompleteSheet) {
            CompletePerformanceView(performance: performance)
                .environmentObject(viewModel)
        }
        .sheet(item: $calendarEventDraft) { draft in
            CalendarEventEditorView(draft: draft) { action in
                switch action {
                case .saved:
                    calendarMessage = "Calendar event added."
                case .canceled:
                    calendarMessage = ""
                case .deleted:
                    calendarMessage = "Calendar event was deleted."
                @unknown default:
                    calendarMessage = ""
                }
                calendarEventDraft = nil
            }
        }
        .onAppear {
            selectInitialProxyGroup()
        }
        .onChange(of: viewModel.groups) { _, _ in
            selectInitialProxyGroup()
        }
    }

    private func deleteEvent(_ performance: Performance) {
        deleteErrorMessage = ""
        isDeletingEvent = true

        let deleteCompletion: (Result<Void, Error>) -> Void = { result in
            isDeletingEvent = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                deleteErrorMessage = error.localizedDescription
            }
        }

        if performance.isCompleted || performance.isCanceled {
            viewModel.deleteFinalizedPerformanceForTesting(
                performanceId: performance.id,
                completion: deleteCompletion
            )
        } else {
            viewModel.deletePerformance(
                performanceId: performance.id,
                completion: deleteCompletion
            )
        }
    }

    private func addToCalendar(_ performance: Performance) {
        calendarMessage = ""
        isPreparingCalendarEvent = true

        viewModel.createCalendarEventDraft(for: performance) { result in
            isPreparingCalendarEvent = false

            switch result {
            case .success(let draft):
                calendarEventDraft = draft
            case .failure(let error):
                calendarMessage = error.localizedDescription
            }
        }
    }

    private func composeReminderEmail(_ performance: Performance) {
        emailMessage = ""

        do {
            let url = try viewModel.reminderEmailURL(for: performance)
            UIApplication.shared.open(url) { success in
                if !success {
                    emailMessage = AppError.emailComposeUnavailable.localizedDescription
                }
            }
        } catch {
            emailMessage = error.localizedDescription
        }
    }

    private func selectInitialProxyGroup() {
        if selectedProxyLeaderId.isEmpty || !proxyGroupLeaders.contains(where: { $0.id == selectedProxyLeaderId }) {
            selectedProxyLeaderId = proxyGroupLeaders.first?.id ?? ""
        }

        if selectedProxyGroupId.isEmpty || !proxyGroupsForSelectedLeader.contains(where: { $0.id == selectedProxyGroupId }) {
            selectedProxyGroupId = proxyGroupsForSelectedLeader.first?.id ?? ""
        }

        let existingGroups = reservedProxyGroups(for: displayedPerformance)
        if selectedExistingProxyGroupId.isEmpty || !existingGroups.contains(where: { $0.id == selectedExistingProxyGroupId }) {
            selectedExistingProxyGroupId = existingGroups.first?.id ?? ""
        }
    }

    private func reserveProxyGroup(_ performance: Performance) {
        guard let group = selectedProxyGroup else { return }

        proxyReservationMessage = ""
        isSavingProxyReservation = true

        viewModel.reserveGroupAsAdmin(group, for: performance) { result in
            isSavingProxyReservation = false

            switch result {
            case .success(let count):
                proxyReservationMessage = "Assigned \(group.leaderName) and reserved \(count) spot(s) for \(group.name)."
                selectedExistingProxyGroupId = group.id
                isEditingGroupAssignment = false
            case .failure(let error):
                proxyReservationMessage = error.localizedDescription
            }
        }
    }

    private func saveGroupAssignment(_ performance: Performance) {
        guard let group = selectedProxyGroup else { return }

        if let existingGroup = selectedExistingProxyGroup(for: performance) {
            replaceProxyGroup(existingGroup, with: group, for: performance)
        } else {
            reserveProxyGroup(performance)
        }
    }

    private func removeProxyGroup(_ group: MusicGroup, from performance: Performance) {
        proxyReservationMessage = ""
        isSavingProxyReservation = true

        viewModel.cancelGroupReservationAsAdmin(group: group, for: performance) { result in
            isSavingProxyReservation = false

            switch result {
            case .success:
                proxyReservationMessage = "Removed group leader assignment for \(group.name)."
                selectedExistingProxyGroupId = reservedProxyGroups(for: displayedPerformance).first?.id ?? ""
                isEditingGroupAssignment = false
            case .failure(let error):
                proxyReservationMessage = error.localizedDescription
            }
        }
    }

    private func replaceProxyGroup(_ existingGroup: MusicGroup, with newGroup: MusicGroup, for performance: Performance) {
        proxyReservationMessage = ""
        isSavingProxyReservation = true

        viewModel.replaceGroupReservationAsAdmin(from: existingGroup, to: newGroup, for: performance) { result in
            isSavingProxyReservation = false

            switch result {
            case .success(let count):
                proxyReservationMessage = "Updated group leader to \(newGroup.leaderName) and reserved \(count) spot(s) for \(newGroup.name)."
                selectedExistingProxyGroupId = newGroup.id
                isEditingGroupAssignment = false
            case .failure(let error):
                proxyReservationMessage = error.localizedDescription
            }
        }
    }
}

struct EventCommentRow: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let comment: EventComment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(viewModel.musicianName(for: comment.userId))
                .font(.headline)
                .foregroundColor(Brand.primary)

            Text(comment.comment)
                .foregroundColor(Brand.secondaryText)

            Text("Updated \(formattedDate(comment.updatedAt))")
                .font(.caption)
                .foregroundColor(Brand.muted)
        }
        .padding(.vertical, 4)
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

struct CompletePerformanceView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let performance: Performance

    @State private var update = ""
    @State private var selectedMusicianIds: Set<String> = []
    @State private var isSaving = false
    @State private var errorMessage = ""

    private var eligibleReservations: [Reservation] {
        viewModel.completionEligibleReservations(for: performance)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Event Update")) {
                    Text(performance.title)
                        .foregroundColor(Brand.primary)
                    TextField("What happened at the event?", text: $update, axis: .vertical)
                        .lineLimit(4...8)
                }

                Section(header: Text("Musicians Who Attended")) {
                    if eligibleReservations.isEmpty {
                        Text("No active signups are available for attendance.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        ForEach(eligibleReservations) { reservation in
                            Button {
                                toggleAttendance(for: reservation.userId)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(viewModel.musicianName(for: reservation))
                                            .foregroundColor(Brand.primary)
                                        Text(viewModel.musicianInstrument(for: reservation))
                                            .font(.caption)
                                            .foregroundColor(Brand.secondaryText)
                                    }

                                    Spacer()

                                    Image(systemName: selectedMusicianIds.contains(reservation.userId) ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(selectedMusicianIds.contains(reservation.userId) ? Brand.primary : Brand.muted)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Complete Event", isWorking: isSaving, action: completeEvent)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Complete Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if selectedMusicianIds.isEmpty {
                    selectedMusicianIds = Set(eligibleReservations.map(\.userId))
                }
            }
        }
        .tint(Brand.primary)
    }

    private func toggleAttendance(for userId: String) {
        if selectedMusicianIds.contains(userId) {
            selectedMusicianIds.remove(userId)
        } else {
            selectedMusicianIds.insert(userId)
        }
    }

    private func completeEvent() {
        errorMessage = ""
        isSaving = true

        viewModel.completePerformance(
            performance,
            update: update,
            attendedMusicianIds: Array(selectedMusicianIds)
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct MusicianSignupRow: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let reservation: Reservation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(viewModel.musicianName(for: reservation))
                .font(.headline)
                .foregroundColor(Brand.primary)
            Text(viewModel.musicianInstrument(for: reservation))
                .foregroundColor(Brand.secondaryText)
            Text(reservation.status.rawValue)
                .font(.caption)
                .foregroundColor(Brand.secondaryText)

            if let groupName = viewModel.groupName(for: reservation) {
                Label("Group: \(groupName)", systemImage: "person.3.sequence")
                    .font(.caption)
                    .foregroundColor(Brand.primary)
            }

            if let groupLeaderName = viewModel.groupSignupLeaderName(for: reservation) {
                Text("Signed up by: \(groupLeaderName)")
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PerformanceFormFields: View {
    @Binding var title: String
    @Binding var date: Date
    @Binding var durationMinutes: Int
    @Binding var maxMusicians: Int
    @Binding var notes: String
    let seniorCenterName: String
    let address: String

    var body: some View {
        Section(header: Text("Performance Info")) {
            TextField("Title", text: $title)

            VStack(alignment: .leading, spacing: 4) {
                Text("Senior Center")
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
                Text(seniorCenterName)
                    .foregroundColor(Brand.primary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Location")
                    .font(.caption)
                    .foregroundColor(Brand.secondaryText)
                Text(address)
                    .foregroundColor(Brand.primary)
            }
        }

        Section(header: Text("Schedule")) {
            DatePicker("Date and time", selection: $date)

            Stepper("Duration: \(durationMinutes) min", value: $durationMinutes, in: 30...180, step: 15)
            Stepper("Max musicians: \(maxMusicians)", value: $maxMusicians, in: 1...20)
        }

        Section(header: Text("Notes")) {
            TextField("Bring music stand, arrive early, etc.", text: $notes, axis: .vertical)
                .lineLimit(3...6)
        }
    }
}

struct EditPerformanceView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let performance: Performance

    @State private var title: String
    @State private var date: Date
    @State private var durationMinutes: Int
    @State private var maxMusicians: Int
    @State private var notes: String
    @State private var showValidationError = false
    @State private var isSaving = false
    @State private var errorMessage = ""

    init(performance: Performance) {
        self.performance = performance
        _title = State(initialValue: performance.title)
        _date = State(initialValue: performance.date)
        _durationMinutes = State(initialValue: performance.durationMinutes)
        _maxMusicians = State(initialValue: performance.maxMusicians)
        _notes = State(initialValue: performance.notes)
    }

    private var displayedSeniorCenterName: String {
        viewModel.seniorCenterName(for: performance)
    }

    private var displayedAddress: String {
        viewModel.seniorCenterLocation(for: performance)
    }

    var body: some View {
        NavigationView {
            Form {
                PerformanceFormFields(
                    title: $title,
                    date: $date,
                    durationMinutes: $durationMinutes,
                    maxMusicians: $maxMusicians,
                    notes: $notes,
                    seniorCenterName: displayedSeniorCenterName,
                    address: displayedAddress
                )

                if showValidationError {
                    Text("Please fill in the event title.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Save Event Changes", isWorking: isSaving, action: saveChanges)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
    }

    private func saveChanges() {
        errorMessage = ""
        showValidationError = false

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanTitle.isEmpty else {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.updatePerformance(
            performanceId: performance.id,
            title: cleanTitle,
            date: date,
            durationMinutes: durationMinutes,
            maxMusicians: maxMusicians,
            notes: cleanNotes
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct CancelPerformanceView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let performance: Performance

    @State private var reason = ""
    @State private var showValidationError = false
    @State private var isSaving = false
    @State private var errorMessage = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Event")) {
                    Text(performance.title)
                        .foregroundColor(Brand.primary)
                    Text(performance.formattedDate)
                        .foregroundColor(Brand.secondaryText)
                }

                Section(header: Text("Cancellation Reason")) {
                    TextField("Reason shown to admins and musicians", text: $reason, axis: .vertical)
                        .lineLimit(4...8)
                }

                if showValidationError {
                    Text("Please enter a cancellation reason.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                DestructiveActionButton(title: "Confirm Event Cancellation", isWorking: isSaving, action: cancelEvent)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Cancel Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
    }

    private func cancelEvent() {
        errorMessage = ""
        showValidationError = false

        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanReason.isEmpty else {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.cancelPerformance(
            performanceId: performance.id,
            reason: cleanReason
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct CreatePerformanceView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var selectedSeniorCenterId = ""
    @State private var date = Self.defaultEventDate()
    @State private var durationMinutes = 60
    @State private var maxMusicians = 4
    @State private var notes = ""
    @State private var isTitleUserEdited = false
    @State private var showValidationError = false
    @State private var isSaving = false
    @State private var errorMessage = ""

    private var selectedSeniorCenter: SeniorCenter? {
        viewModel.seniorCenters.first { $0.id == selectedSeniorCenterId }
    }

    private static func defaultEventDate() -> Date {
        let calendar = Calendar.current
        let baseDate = calendar.date(byAdding: .day, value: 7, to: Date()) ?? Date()
        return calendar.date(bySettingHour: 15, minute: 0, second: 0, of: baseDate) ?? baseDate
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Performance Info")) {
                    TextField("Title", text: $title)
                        .onChange(of: title) { _, newValue in
                            isTitleUserEdited = newValue != generatedTitle
                        }

                    if viewModel.seniorCenters.isEmpty {
                        Text("Add a senior center before creating an event.")
                            .foregroundColor(Brand.secondaryText)
                    } else {
                        Picker("Senior Center", selection: $selectedSeniorCenterId) {
                            ForEach(viewModel.seniorCenters) { center in
                                Text(center.name).tag(center.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: selectedSeniorCenterId) { _, _ in
                            applySelectedCenterDefaults()
                            updateGeneratedTitle()
                        }
                    }

                    if let selectedSeniorCenter {
                        Text(selectedSeniorCenter.location)
                            .foregroundColor(Brand.secondaryText)
                    }
                }

                Section(header: Text("Schedule")) {
                    DatePicker("Date and time", selection: $date)
                        .onChange(of: date) { _, _ in
                            updateGeneratedTitle()
                        }
                    Stepper("Duration: \(durationMinutes) min", value: $durationMinutes, in: 30...180, step: 15)
                    Stepper("Max musicians: \(maxMusicians)", value: $maxMusicians, in: 1...20)
                }

                Section(header: Text("Notes")) {
                    TextField("Bring music stand, arrive early, etc.", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }

                if showValidationError {
                    Text("Please enter a title and select a senior center.")
                        .foregroundColor(Brand.red)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .foregroundColor(Brand.red)
                }

                PrimaryActionButton(title: "Create Event", isWorking: isSaving, action: createPerformance)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .navigationTitle("Create Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .tint(Brand.primary)
        .onAppear {
            selectFirstCenter()
        }
        .onChange(of: viewModel.seniorCenters) { _, _ in
            selectFirstCenter()
            updateGeneratedTitle()
        }
    }

    private func createPerformance() {
        errorMessage = ""

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanTitle.isEmpty, let selectedSeniorCenter else {
            showValidationError = true
            return
        }

        isSaving = true

        viewModel.createPerformance(
            title: cleanTitle,
            seniorCenter: selectedSeniorCenter,
            date: date,
            durationMinutes: durationMinutes,
            maxMusicians: maxMusicians,
            notes: cleanNotes
        ) { result in
            isSaving = false

            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func selectFirstCenter() {
        if selectedSeniorCenterId.isEmpty, let center = viewModel.seniorCenters.first {
            selectedSeniorCenterId = center.id
            applySelectedCenterDefaults()
            updateGeneratedTitle()
        }
    }

    private func applySelectedCenterDefaults() {
        guard let selectedSeniorCenter else { return }

        if let centerMaxMusicians = selectedSeniorCenter.maxMusicians {
            maxMusicians = centerMaxMusicians
        }

        notes = selectedSeniorCenter.comments
    }

    private func updateGeneratedTitle() {
        guard let selectedSeniorCenter else { return }
        guard !isTitleUserEdited else { return }

        title = "\(selectedSeniorCenter.name) - \(eventMonthName)"
    }

    private var generatedTitle: String {
        guard let selectedSeniorCenter else { return "" }
        return "\(selectedSeniorCenter.name) - \(eventMonthName)"
    }

    private var eventMonthName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM"
        return formatter.string(from: date)
    }
}

// MARK: - Shared Components

struct PrimaryActionButton: View {
    let title: String
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView()
                        .tint(.white)
                }

                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundColor(.white)
            .background(isWorking ? Brand.muted : Brand.primaryButton)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
    }
}

struct DestructiveActionButton: View {
    let title: String
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView()
                        .tint(.white)
                }

                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundColor(.white)
            .background(isWorking ? Brand.muted : Brand.red)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
    }
}

struct BrandLogoMark: View {
    let size: CGFloat

    var body: some View {
        Image("ChordsForGoodLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
            .shadow(color: Brand.primary.opacity(0.14), radius: 12, x: 0, y: 8)
            .accessibilityLabel("Chords for Good logo")
    }
}

struct InfoCard<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundColor(Brand.primary)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundColor(Brand.primary)
        }
        .padding()
        .background(Brand.surface)
        .cornerRadius(16)
    }
}
