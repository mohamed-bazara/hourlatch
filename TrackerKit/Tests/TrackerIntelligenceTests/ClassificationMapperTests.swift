import Testing
import TrackerCore
@testable import TrackerIntelligence

@Suite("ClassificationMapper")
struct ClassificationMapperTests {
    private func map(_ answer: LLMAnswer, _ request: LLMClassificationRequest = Fixtures.request()) -> Classification {
        ClassificationMapper.classification(from: answer, for: request)
    }

    // MARK: Category validation

    @Test func unknownCategoryBecomesOther() {
        #expect(map(Fixtures.answer(category: "gaming")).categoryID == "other")
        #expect(map(Fixtures.answer(category: "")).categoryID == "other")
    }

    @Test func categoryIsNormalized() {
        #expect(map(Fixtures.answer(category: " Coding ", project: "client-x")).categoryID == "coding")
    }

    @Test func sourceIsLLM() {
        #expect(map(Fixtures.answer()).source == .llm)
        #expect(map(Fixtures.answer()).isPrivacyZone == false)
    }

    // MARK: Distraction

    @Test func distractionOverridesNonDistractingCategory() {
        let result = map(Fixtures.answer(category: "research", scope: .work, distraction: true, project: "client-x"))
        #expect(result.categoryID == "entertainment")
        #expect(result.productivity == .distracting)
        #expect(result.scope == .personal)
        #expect(result.projectName == nil)
        #expect(result.organization == nil)
        #expect(result.activityType == .consumption)
    }

    @Test func distractionOnSocialMediaBecomesSocial() {
        let result = map(Fixtures.answer(category: "communication", distraction: true), Fixtures.request(domain: "instagram.com"))
        #expect(result.categoryID == "social")
    }

    @Test func distractingCategoryIsKept() {
        let result = map(Fixtures.answer(category: "social", scope: .work, distraction: false))
        #expect(result.categoryID == "social")
        #expect(result.scope == .personal)
    }

    @Test func youTubeIsAlwaysDistraction() {
        let result = map(
            Fixtures.answer(category: "coding", scope: .work, distraction: false, project: "client-x", confidence: 95),
            Fixtures.request(domain: "youtube.com", profileScope: .work, profileOrganization: "Agency")
        )
        #expect(result.categoryID == "entertainment")
        #expect(result.scope == .personal)
        #expect(result.projectName == nil)
    }

    @Test func fixedDistractionRuleIsCertain() {
        let result = map(Fixtures.answer(category: "entertainment", scope: .personal, distraction: true, confidence: 40), Fixtures.request(domain: "m.youtube.com"))
        #expect(result.confidence == 0.95)
        #expect(!result.needsReview)
    }

    @Test func spotifyInForegroundIsDistraction() {
        let result = map(Fixtures.answer(category: "other", scope: .personal), Fixtures.request(bundleID: "com.spotify.client"))
        #expect(result.categoryID == "entertainment")
    }

    @Test func localhostIsAlwaysWork() {
        let result = map(
            Fixtures.answer(category: "entertainment", scope: .personal, distraction: true, project: "client-x", activity: .implementation),
            Fixtures.request(domain: "localhost", profileScope: .personal)
        )
        #expect(result.categoryID == "coding")
        #expect(result.scope == .work)
        #expect(result.projectName == "client-x")
        #expect(result.organization == "Agency")
        #expect(result.activityType == .implementation)
    }

    @Test func localDevelopmentHosts() {
        for host in ["localhost", "127.0.0.1", "app.local", "shop.test", "api.localhost"] {
            #expect(UserRule.isLocalDevelopmentHost(host), "\(host)")
        }
        #expect(!UserRule.isLocalDevelopmentHost("localhost.example.com"))
        #expect(!UserRule.isLocalDevelopmentHost("testing.de"))
    }

    // MARK: Review flag

    @Test func lowConfidenceNeedsReview() {
        let result = map(Fixtures.answer(category: "coding", project: "client-x", confidence: 65))
        #expect(result.needsReview)
        #expect(result.confidence == 0.65)
    }

    @Test func workResearchWithoutProjectNeedsReview() {
        let noProject = map(Fixtures.answer(category: "research", project: "", confidence: 95))
        #expect(noProject.needsReview)
        #expect(noProject.confidence == 0.5)
        let catchAll = map(Fixtures.answer(category: "research", project: "Other", confidence: 95))
        #expect(catchAll.needsReview)
        #expect(catchAll.projectName == "Other")
        #expect(catchAll.confidence == 0.5)
    }

    @Test func confidentWorkWithProjectNeedsNoReview() {
        #expect(!map(Fixtures.answer(category: "research", project: "client-x", confidence: 90)).needsReview)
        #expect(!map(Fixtures.answer(category: "coding", project: "", confidence: 70)).needsReview)
    }

    @Test func personalResearchNeedsNoReview() {
        #expect(!map(Fixtures.answer(category: "research", scope: .personal, confidence: 90)).needsReview)
    }

    @Test func confidenceIsClamped() {
        #expect(map(Fixtures.answer(category: "coding", project: "client-x", confidence: 150)).confidence == 1.0)
        #expect(map(Fixtures.answer(category: "coding", project: "client-x", confidence: -5)).confidence == 0.0)
    }

    // MARK: Projects & organizations

    @Test func unknownProjectBecomesNil() {
        let result = map(Fixtures.answer(category: "coding", project: "Invented Project"))
        #expect(result.projectName == nil)
        #expect(result.organization == "Agency") // default work organization
    }

    @Test func knownProjectIsMatchedCaseInsensitively() {
        let result = map(Fixtures.answer(category: "design", project: " products website "))
        #expect(result.projectName == "Products Website")
        #expect(result.organization == "Products")
    }

    @Test func fallbackProjectIsAccepted() {
        let result = map(
            Fixtures.answer(category: "research", project: "other"),
            Fixtures.request(profileScope: .work, profileOrganization: "Products")
        )
        #expect(result.projectName == "Other")
        #expect(result.organization == "Products")
    }

    @Test func personalScopeHasNoProjectOrOrganization() {
        let result = map(Fixtures.answer(category: "personal", scope: .work, project: "client-x"))
        #expect(result.scope == .personal)
        #expect(result.projectName == nil)
        #expect(result.organization == nil)
    }

    @Test func workWithoutProjectUsesProfileOrganization() {
        let result = map(
            Fixtures.answer(category: "communication", project: ""),
            Fixtures.request(profileScope: .work, profileOrganization: "Products")
        )
        #expect(result.organization == "Products")
        #expect(result.projectName == nil)
    }

    // MARK: Topic

    @Test func topicIsSanitized() {
        #expect(map(Fixtures.answer(topic: "Mail an max@example.com")).topic == "Mail an")
        #expect(map(Fixtures.answer(topic: "   ")).topic == nil)
    }

    // MARK: Areas (docs/11)

    private var areaRequestProjects: [KnownProject] {
        [
            KnownProject(name: "client-x", organization: "Agency", areaID: 1, areaName: "Agency"),
            KnownProject(name: "Music theory", areaID: 3, areaName: "Personal Hobbies"),
            KnownProject(name: "No area"),
        ]
    }

    @Test func knownAreaIsUsed() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        #expect(map(Fixtures.answer(category: "coding", area: " products "), request).areaID == 2)
    }

    @Test func unknownAreaBecomesNil() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        #expect(map(Fixtures.answer(area: "Erfunden"), request).areaID == nil)
        #expect(map(Fixtures.answer(area: "Agency")).areaID == nil) // request without areas
    }

    @Test func projectAreaWinsOverNamedArea() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "coding", project: "client-x", area: "Products"), request)
        #expect(result.projectName == "client-x")
        #expect(result.areaID == 1)
    }

    @Test func privateProjectWithAreaIsKept() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "research", scope: .personal, project: "Music theory",
                                         activity: .learning), request)
        #expect(result.projectName == "Music theory")
        #expect(result.areaID == 3)
        #expect(result.activityType == .learning)
        #expect(result.organization == nil)
        // A private answer never gets a project without area.
        #expect(map(Fixtures.answer(scope: .personal, project: "No area"), request).projectName == nil)
    }

    @Test func distractionGoesToConsumptionArea() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "entertainment", distraction: true, area: "Agency"), request)
        #expect(result.areaID == 4)
        #expect(result.activityType == .consumption)
        #expect(map(Fixtures.answer(category: "entertainment", distraction: true, area: "Personal Hobbies"), request).areaID == 3)
    }

    @Test func youTubeAlwaysStaysInConsumption() {
        let request = Fixtures.request(domain: "www.youtube.com", projects: areaRequestProjects, areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "research", scope: .personal, activity: .learning,
                                         area: "Personal Hobbies"), request)
        #expect(result.areaID == 4)
        #expect(result.categoryID == "entertainment")
    }

    @Test func workProfileAreaBeatsTheModelsArea() {
        let request = Fixtures.request(profileScope: .work, profileOrganization: "Products", projects: areaRequestProjects,
                                       areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "communication", area: "Agency"), request)
        #expect(result.organization == "Products")
        #expect(result.areaID == 2)
        // A known project still wins.
        #expect(map(Fixtures.answer(category: "coding", project: "client-x"), request).areaID == 1)
    }

    @Test func namedAreaMustFitTheScope() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        // Private time is never filed under a work area …
        #expect(map(Fixtures.answer(category: "research", scope: .personal, activity: .learning, area: "Agency"), request).areaID == nil)
        // … and work never under a private area.
        let work = map(Fixtures.answer(category: "coding", scope: .work, area: "Personal Hobbies"), request)
        #expect(work.areaID == nil)
        #expect(work.scope == .work)
    }

    @Test func workAnswerWithAPrivateProjectBecomesPrivate() {
        let request = Fixtures.request(projects: areaRequestProjects, areas: Fixtures.areas)
        let result = map(Fixtures.answer(category: "research", scope: .work, project: "Music theory"), request)
        #expect(result.scope == .personal)
        #expect(result.projectName == "Music theory")
        #expect(result.areaID == 3)
        #expect(result.organization == nil)
    }

    @Test func renamedConsumptionAreaIsStillFound() {
        var areas = Fixtures.areas
        areas[3].name = "Streaming"
        let request = Fixtures.request(projects: areaRequestProjects, areas: areas)
        #expect(map(Fixtures.answer(category: "entertainment", distraction: true), request).areaID == 4)
    }
}
