import XCTest
import Metal
@testable import Halation65M0

final class MetalPipelineBenchmarkTests: XCTestCase {
    private func device() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw XCTSkip("Requires a physical Apple7+ GPU; CI build does not certify GPU execution")
        }
        return device
    }

    func testFullRecipeBridgeAndMalformedInput() throws {
        let bridge = LutEngineBridge()
        XCTAssertEqual(bridge.loadCubes(base:M2StressFixtures.baseCube,look:M2StressFixtures.lookCube),0)
        func checksum(_ recipe: H65ColorRecipe) -> UInt32 {
            let slot = bridge.reserveWriteSlot()
            XCTAssertGreaterThanOrEqual(slot,0)
            guard slot >= 0 else { return 0 }
            let status = bridge.bake(slot:slot,recipe:recipe)
            XCTAssertEqual(status,0)
            guard status == 0 else { bridge.cancelWrite(); return 0 }
            let value = bridge.checksum(forSlot:slot)
            bridge.publishSlot(slot)
            return value
        }
        var recipe = LutEngineBridge.defaultRecipe(mode:2)
        let original = checksum(recipe)
        recipe.lookOpacity = 0
        XCTAssertNotEqual(checksum(recipe),original,"Look opacity must reach the core")
        recipe = LutEngineBridge.defaultRecipe(mode:2); recipe.baseOpacity = 0
        XCTAssertNotEqual(checksum(recipe),original,"Base opacity must reach the core")
        recipe = LutEngineBridge.defaultRecipe(mode:2); recipe.whiteBalanceGM = 0.4
        XCTAssertNotEqual(checksum(recipe),original,"Second WB axis must reach the core")
        let slot = bridge.reserveWriteSlot()
        recipe.whiteBalanceAB = .nan
        XCTAssertEqual(bridge.bake(slot:slot,recipe:recipe),-1)
        bridge.cancelWrite()
        XCTAssertNotEqual(bridge.loadCubes(base:Data("bad".utf8),look:M2StressFixtures.lookCube),0)
        recipe = LutEngineBridge.defaultRecipe(mode:2)
        XCTAssertEqual(checksum(recipe),original,"Failed parse must preserve the previously installed pair")
    }

    func testProductionPass0AndMockDualPlaneCorrectness() throws {
        let gpu = try device()
        let pass0 = try M2Step3Validation(device:gpu,progress:{ _ in }).run()
        XCTAssertTrue(pass0.correctnessPassed)
        XCTAssertEqual(pass0.cases.count,18)
        let pass1 = try M2Step4Validation(device:gpu,progress:{ _ in }).run()
        XCTAssertTrue(pass1.passed)
        XCTAssertEqual(pass1.cases.count,3)
    }

    func testProductionPass2CorrectnessAndBenchmarkEvidence() throws {
        let result = try M2Step5Validation.run(device:device())
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.cases.count,432)
        XCTAssertTrue(result.dither.passed)
        let attachment = XCTAttachment(data:try JSONEncoder().encode(result),uniformTypeIdentifier:"public.json")
        attachment.name = "Pass2 production GPU numerical and isolated command timing"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testStrictPass2CommandBudgetWhenExplicitlyRequested() throws {
        guard ProcessInfo.processInfo.environment["H65_STRICT_GPU_GATES"] == "1" else {
            throw XCTSkip("Enable H65_STRICT_GPU_GATES=1 on the target device; pending gates must not be silently waived")
        }
        let result = try M2Step5Validation.run(device:device())
        for benchmark in result.benchmarks {
            XCTAssertEqual(benchmark.commandMS.samples,120)
            XCTAssertLessThan(benchmark.commandMS.max,0.25,"Strict Step5 command interval proxy; exclusive GPU execution still requires Trace")
        }
    }

    func testAutomatedSuccessCannotCloseExternalExitGates() {
        var facts = M2SuiteFacts()
        facts.complete = true; facts.routesCompleted = 3; facts.syntheticPassed = true
        facts.completedFrames = 10_000; facts.auditedFrames = 100
        facts.switches = 50; facts.successfulWakes = 50; facts.stressRoutes = 3
        XCTAssertTrue(M2ExitGatePolicy.automatedChecksPassed(facts))
        XCTAssertFalse(M2ExitGatePolicy.evaluate(facts).allSatisfy { $0.status == .passed })
        facts.encodeViolations = 1
        XCTAssertFalse(M2ExitGatePolicy.automatedChecksPassed(facts))
        XCTAssertEqual(M2ExitGatePolicy.evaluate(facts)[2].status,.failed)
    }
}
