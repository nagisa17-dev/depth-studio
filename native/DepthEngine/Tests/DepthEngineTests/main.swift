// 테스트 러너 진입점 — swift test 대신 이 executable을 실행해 전체 테스트를 구동한다 (L-004 참고)
import Foundation
import DepthEngineTestSupport

struct TestCaseEntry {
    let name: String
    let run: () async throws -> Void
}

let allTests: [TestCaseEntry] = [
    TestCaseEntry(name: "IPCCodecRoundtripTests.testRoundtripAllMessageTypesInOneChunk") {
        try IPCCodecRoundtripTests().testRoundtripAllMessageTypesInOneChunk()
    },
    TestCaseEntry(name: "IPCCodecFuzzTests.testDecoderRecoversFramesAcrossRandomChunkBoundaries") {
        try IPCCodecFuzzTests().testDecoderRecoversFramesAcrossRandomChunkBoundaries()
    },
    TestCaseEntry(name: "IPCCodecErrorTests.testOversizeHeaderRejectedBeforeAllocation") {
        IPCCodecErrorTests().testOversizeHeaderRejectedBeforeAllocation()
    },
    TestCaseEntry(name: "IPCCodecErrorTests.testTruncatedStreamIsNotAtBoundary") {
        try IPCCodecErrorTests().testTruncatedStreamIsNotAtBoundary()
    },
    TestCaseEntry(name: "FixtureValidationIntegrationTests.testCFR30FixturePassesValidation") {
        try await FixtureValidationIntegrationTests().testCFR30FixturePassesValidation()
    },
    TestCaseEntry(name: "FixtureValidationIntegrationTests.testVFRFixtureIsNotCFR30") {
        try await FixtureValidationIntegrationTests().testVFRFixtureIsNotCFR30()
    },
    TestCaseEntry(name: "FixtureValidationIntegrationTests.testCFR2997FixtureIsNotCFR30ButFrameCountIsClose") {
        try await FixtureValidationIntegrationTests().testCFR2997FixtureIsNotCFR30ButFrameCountIsClose()
    },
    TestCaseEntry(name: "StdoutPurityLintTests.testEngineSourcesContainNoPrintCalls") {
        try StdoutPurityLintTests().testEngineSourcesContainNoPrintCalls()
    },
    TestCaseEntry(name: "SamplerLogicTests.testCFR24FiveSeconds") {
        try SamplerLogicTests().testCFR24FiveSeconds()
    },
    TestCaseEntry(name: "SamplerLogicTests.testCFR60TwoSeconds") {
        try SamplerLogicTests().testCFR60TwoSeconds()
    },
    TestCaseEntry(name: "SamplerLogicTests.testVFRPatternMatchesBruteForce") {
        try SamplerLogicTests().testVFRPatternMatchesBruteForce()
    },
    TestCaseEntry(name: "SamplerLogicTests.testRebaseInvarianceToAbsoluteStartOffset") {
        try SamplerLogicTests().testRebaseInvarianceToAbsoluteStartOffset()
    },
    TestCaseEntry(name: "SamplerLogicTests.testTailFillDuplicatesLastFrameWhenSourceEndsEarly") {
        try SamplerLogicTests().testTailFillDuplicatesLastFrameWhenSourceEndsEarly()
    },
    TestCaseEntry(name: "SamplerLogicTests.testOutputCountMinimumIsOne") {
        try SamplerLogicTests().testOutputCountMinimumIsOne()
    },
    TestCaseEntry(name: "PostProcessTests.testPercentilesUniformRamp") {
        try PostProcessTests().testPercentilesUniformRamp()
    },
    TestCaseEntry(name: "PostProcessTests.testPercentilesDegenerateConstantArray") {
        try PostProcessTests().testPercentilesDegenerateConstantArray()
    },
    TestCaseEntry(name: "PostProcessTests.testPercentilesEmptyArray") {
        try PostProcessTests().testPercentilesEmptyArray()
    },
    TestCaseEntry(name: "PostProcessTests.testNormalizeClampMapsRangeToZeroOne") {
        try PostProcessTests().testNormalizeClampMapsRangeToZeroOne()
    },
    TestCaseEntry(name: "PostProcessTests.testNormalizeClampClampsOutliers") {
        try PostProcessTests().testNormalizeClampClampsOutliers()
    },
    TestCaseEntry(name: "PostProcessTests.testNormalizeClampDegenerateRangeFillsHalf") {
        try PostProcessTests().testNormalizeClampDegenerateRangeFillsHalf()
    },
    TestCaseEntry(name: "PostProcessTests.testInvertFlips") {
        try PostProcessTests().testInvertFlips()
    },
    TestCaseEntry(name: "PostProcessTests.testEmaStepFirstFrameInitializesAsIs") {
        try PostProcessTests().testEmaStepFirstFrameInitializesAsIs()
    },
    TestCaseEntry(name: "PostProcessTests.testEmaStepWeightsCurrentByAlpha") {
        try PostProcessTests().testEmaStepWeightsCurrentByAlpha()
    },
    TestCaseEntry(name: "PostProcessTests.testEmaStepProductionAlphaWeighting") {
        try PostProcessTests().testEmaStepProductionAlphaWeighting()
    },
    TestCaseEntry(name: "PostProcessTests.testSanitizeNonFiniteReplacesWithFiniteMinimum") {
        try PostProcessTests().testSanitizeNonFiniteReplacesWithFiniteMinimum()
    },
    TestCaseEntry(name: "PostProcessTests.testSanitizeNonFiniteAllNonFiniteFrame") {
        try PostProcessTests().testSanitizeNonFiniteAllNonFiniteFrame()
    },
    TestCaseEntry(name: "PostProcessTests.testSanitizeNonFiniteAllFiniteIsNoOp") {
        try PostProcessTests().testSanitizeNonFiniteAllFiniteIsNoOp()
    },
    TestCaseEntry(name: "PostProcessTests.testPercentilesGuardsAgainstNonFiniteWithoutPriorSanitize") {
        try PostProcessTests().testPercentilesGuardsAgainstNonFiniteWithoutPriorSanitize()
    },
    TestCaseEntry(name: "PostProcessTests.testPercentilesAllNonFiniteReturnsZero") {
        try PostProcessTests().testPercentilesAllNonFiniteReturnsZero()
    },
    TestCaseEntry(name: "PostProcessTests.testEmaStepNonFinitePreviousResetsToCurrent") {
        try PostProcessTests().testEmaStepNonFinitePreviousResetsToCurrent()
    },
    TestCaseEntry(name: "PostProcessTests.testEmaStepRecoversOnNextFiniteFrameAfterNonFiniteReset") {
        try PostProcessTests().testEmaStepRecoversOnNextFiniteFrameAfterNonFiniteReset()
    },
    TestCaseEntry(name: "PostProcessTests.testDepthPostProcessorSanitizesMixedNonFiniteFrameWithoutTrapping") {
        try PostProcessTests().testDepthPostProcessorSanitizesMixedNonFiniteFrameWithoutTrapping()
    },
    TestCaseEntry(name: "PostProcessTests.testDepthPostProcessorAllNaNFrameFallsBackToMidGrayAndWarnsOnce") {
        try PostProcessTests().testDepthPostProcessorAllNaNFrameFallsBackToMidGrayAndWarnsOnce()
    },
    TestCaseEntry(name: "PostProcessTests.testPerPixelEMADeterministicForSameInputTwice") {
        try PostProcessTests().testPerPixelEMADeterministicForSameInputTwice()
    },
    TestCaseEntry(name: "PostProcessTests.testSmoothingZeroMatchesNoSmoothingPath") {
        try PostProcessTests().testSmoothingZeroMatchesNoSmoothingPath()
    },
    TestCaseEntry(name: "PostProcessTests.testGrayscaleLuminanceIsMonotone") {
        try PostProcessTests().testGrayscaleLuminanceIsMonotone()
    },
    TestCaseEntry(name: "PostProcessTests.testInfernoViridisLUTEndpointsMatchReferenceValues") {
        try PostProcessTests().testInfernoViridisLUTEndpointsMatchReferenceValues()
    },
    TestCaseEntry(name: "PostProcessTests.testColormapLUTValuesAreInUnitRange") {
        try PostProcessTests().testColormapLUTValuesAreInUnitRange()
    },
    TestCaseEntry(name: "PostProcessTests.testColormapStylesProduceNonGrayOutput") {
        try PostProcessTests().testColormapStylesProduceNonGrayOutput()
    },
    TestCaseEntry(name: "PipelineIntegrationTests.testCFR24Fixture") {
        try await PipelineIntegrationTests().testCFR24Fixture()
    },
    TestCaseEntry(name: "PipelineIntegrationTests.testCFR30Fixture") {
        try await PipelineIntegrationTests().testCFR30Fixture()
    },
    TestCaseEntry(name: "PipelineIntegrationTests.testCFR60Fixture") {
        try await PipelineIntegrationTests().testCFR60Fixture()
    },
    TestCaseEntry(name: "PipelineIntegrationTests.testVFRFixture") {
        try await PipelineIntegrationTests().testVFRFixture()
    },
    TestCaseEntry(name: "PipelineIntegrationTests.testPortraitFixtureIsRotatedAndValid") {
        try await PipelineIntegrationTests().testPortraitFixtureIsRotatedAndValid()
    },
    TestCaseEntry(name: "RotationMarkersIntegrationTests.testPreprocessingCornerMappingForAllRotations") {
        try await RotationMarkersIntegrationTests().testPreprocessingCornerMappingForAllRotations()
    },
    TestCaseEntry(name: "RotationMarkersIntegrationTests.testMarkers0EndToEnd") {
        try await RotationMarkersIntegrationTests().testMarkers0EndToEnd()
    },
    TestCaseEntry(name: "RotationMarkersIntegrationTests.testMarkers90EndToEnd") {
        try await RotationMarkersIntegrationTests().testMarkers90EndToEnd()
    },
    TestCaseEntry(name: "RotationMarkersIntegrationTests.testMarkers180EndToEnd") {
        try await RotationMarkersIntegrationTests().testMarkers180EndToEnd()
    },
    TestCaseEntry(name: "RotationMarkersIntegrationTests.testMarkers270EndToEnd") {
        try await RotationMarkersIntegrationTests().testMarkers270EndToEnd()
    },
    TestCaseEntry(name: "SceneCutTests.testL1DistanceZeroForIdenticalHistograms") {
        try SceneCutTests().testL1DistanceZeroForIdenticalHistograms()
    },
    TestCaseEntry(name: "SceneCutTests.testL1DistanceMaxForDisjointHistograms") {
        try SceneCutTests().testL1DistanceMaxForDisjointHistograms()
    },
    TestCaseEntry(name: "SceneCutTests.testL1DistanceIsSymmetric") {
        try SceneCutTests().testL1DistanceIsSymmetric()
    },
    TestCaseEntry(name: "SceneCutTests.testSceneCutDetectorFirstFrameNeverTriggersReset") {
        try SceneCutTests().testSceneCutDetectorFirstFrameNeverTriggersReset()
    },
    TestCaseEntry(name: "SceneCutTests.testScenecutFixtureTriggersExactlyAtHardCuts") {
        try await SceneCutTests().testScenecutFixtureTriggersExactlyAtHardCuts()
    },
    TestCaseEntry(name: "SceneCutTests.testGradientMotionFixtureNeverTriggersFalsePositive") {
        try await SceneCutTests().testGradientMotionFixtureNeverTriggersFalsePositive()
    },
    TestCaseEntry(name: "EngineContractTests.testWrappingPassesThroughExistingEngineError") {
        try EngineContractTests().testWrappingPassesThroughExistingEngineError()
    },
    TestCaseEntry(name: "EngineContractTests.testWrappingWrapsNonEngineErrorAsUnknownError") {
        try EngineContractTests().testWrappingWrapsNonEngineErrorAsUnknownError()
    },
    TestCaseEntry(name: "EngineContractTests.testEstimatedOutputBytesFormula") {
        try EngineContractTests().testEstimatedOutputBytesFormula()
    },
    TestCaseEntry(name: "EngineContractTests.testEstimatedOutputBytesZeroDuration") {
        try EngineContractTests().testEstimatedOutputBytesZeroDuration()
    },
    TestCaseEntry(name: "EngineContractTests.testGateCheckAllPassing") {
        try EngineContractTests().testGateCheckAllPassing()
    },
    TestCaseEntry(name: "EngineContractTests.testGateCheckInferenceFpsBelow30Fails") {
        try EngineContractTests().testGateCheckInferenceFpsBelow30Fails()
    },
    TestCaseEntry(name: "EngineContractTests.testGateCheckRTFAbove1Fails") {
        try EngineContractTests().testGateCheckRTFAbove1Fails()
    },
    TestCaseEntry(name: "EngineContractTests.testGateCheckRollingFpsBelow30Fails") {
        try EngineContractTests().testGateCheckRollingFpsBelow30Fails()
    },
    TestCaseEntry(name: "EngineContractTests.testGateCheckBoundaryValuesPass") {
        try EngineContractTests().testGateCheckBoundaryValuesPass()
    },
    TestCaseEntry(name: "BenchmarkCollectorTests.testRollingFpsMinExactlyThirtyAtExactBoundary") {
        try BenchmarkCollectorTests().testRollingFpsMinExactlyThirtyAtExactBoundary()
    },
    TestCaseEntry(name: "BenchmarkCollectorTests.testRollingFpsMinAt29Point9UniformHitsExactTieAtThirty") {
        try BenchmarkCollectorTests().testRollingFpsMinAt29Point9UniformHitsExactTieAtThirty()
    },
    TestCaseEntry(name: "BenchmarkCollectorTests.testRollingFpsMinBelowThirtyForUnambiguouslySlowerStream") {
        try BenchmarkCollectorTests().testRollingFpsMinBelowThirtyForUnambiguouslySlowerStream()
    },
    TestCaseEntry(name: "BenchmarkCollectorTests.testRollingFpsMinAt30Point1UniformHitsExactTieAboveThirty") {
        try BenchmarkCollectorTests().testRollingFpsMinAt30Point1UniformHitsExactTieAboveThirty()
    },
    TestCaseEntry(name: "BenchmarkCollectorTests.testEventExactlyAtWindowLowerBoundaryIsExcluded") {
        try BenchmarkCollectorTests().testEventExactlyAtWindowLowerBoundaryIsExcluded()
    },
    TestCaseEntry(name: "SamplerEdgeCaseTests.testSingleFrameSourceProducesAllDuplicatesAfterFirst") {
        try SamplerEdgeCaseTests().testSingleFrameSourceProducesAllDuplicatesAfterFirst()
    },
    TestCaseEntry(name: "SamplerEdgeCaseTests.testFirstSourcePTSAheadOfSeveralTargetsUsesFirstFrameForLeadingSlots") {
        try SamplerEdgeCaseTests().testFirstSourcePTSAheadOfSeveralTargetsUsesFirstFrameForLeadingSlots()
    },
    TestCaseEntry(name: "SamplerEdgeCaseTests.testTenMinute2997DriftDoesNotDesyncOutputCount") {
        try SamplerEdgeCaseTests().testTenMinute2997DriftDoesNotDesyncOutputCount()
    },
    TestCaseEntry(name: "SamplerEdgeCaseTests.testOutputCountRoundHalfBoundary") {
        try SamplerEdgeCaseTests().testOutputCountRoundHalfBoundary()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testDropsIntermediateFramesWhileBusyKeepsOnlyLatest") {
        try PreviewThrottlerTests().testDropsIntermediateFramesWhileBusyKeepsOnlyLatest()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testOfferIsNoOpWhenPreviewDisabled") {
        try PreviewThrottlerTests().testOfferIsNoOpWhenPreviewDisabled()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testTimeGateDropsFramesFasterThanTargetInterval") {
        try PreviewThrottlerTests().testTimeGateDropsFramesFasterThanTargetInterval()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testAutoDegradeTriggersWhenThroughputDropsMoreThanFivePercent") {
        try PreviewThrottlerTests().testAutoDegradeTriggersWhenThroughputDropsMoreThanFivePercent()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testAutoDegradeStaysAtFiveWithinTolerance") {
        try PreviewThrottlerTests().testAutoDegradeStaysAtFiveWithinTolerance()
    },
    TestCaseEntry(name: "PreviewThrottlerTests.testAutoDegradeDoesNotFurtherReduceFromTwoOrOff") {
        try PreviewThrottlerTests().testAutoDegradeDoesNotFurtherReduceFromTwoOrOff()
    },
    TestCaseEntry(name: "VideoEncoderTests.testPartialFileNamesAreUniquePerInvocationForSameOutput") {
        try VideoEncoderTests().testPartialFileNamesAreUniquePerInvocationForSameOutput()
    },
    TestCaseEntry(name: "VideoEncoderTests.testStalePartialFromAnotherJobIsNotTouched") {
        try VideoEncoderTests().testStalePartialFromAnotherJobIsNotTouched()
    },
    TestCaseEntry(name: "VideoEncoderTests.testAppendAfterCancelThrowsPromptlyRatherThanHanging") {
        try VideoEncoderTests().testAppendAfterCancelThrowsPromptlyRatherThanHanging()
    },
    TestCaseEntry(name: "VideoEncoderTests.testAppendWaitTimeoutConstantIsThirtySeconds") {
        try VideoEncoderTests().testAppendWaitTimeoutConstantIsThirtySeconds()
    },
    TestCaseEntry(name: "VideoEncoderTests.testAppendDuplicateWithWrongBufferThrowsInternalInvariantInsteadOfCrashing") {
        try VideoEncoderTests().testAppendDuplicateWithWrongBufferThrowsInternalInvariantInsteadOfCrashing()
    },
    TestCaseEntry(name: "VideoEncoderTests.testAppendUniqueWithSameBufferTwiceThrowsInternalInvariant") {
        try VideoEncoderTests().testAppendUniqueWithSameBufferTwiceThrowsInternalInvariant()
    },
    TestCaseEntry(name: "VideoEncoderTests.testDistinctBuffersSeenCapsAtSixtyFour") {
        try VideoEncoderTests().testDistinctBuffersSeenCapsAtSixtyFour()
    },
    TestCaseEntry(name: "OutputValidatorTests.testSingleFrameOutputIsTriviallyCFR") {
        try await OutputValidatorTests().testSingleFrameOutputIsTriviallyCFR()
    },
    TestCaseEntry(name: "OutputValidatorTests.testExplicitWrongExpectedFrameCountFailsEvenForWellFormedFile") {
        try await OutputValidatorTests().testExplicitWrongExpectedFrameCountFailsEvenForWellFormedFile()
    },
    TestCaseEntry(name: "OutputValidatorTests.testNilExpectedFrameCountFallsBackToSelfProbedDuration") {
        try await OutputValidatorTests().testNilExpectedFrameCountFallsBackToSelfProbedDuration()
    },
    TestCaseEntry(name: "OutputValidatorTests.testFirstPTSExactZeroForWellFormedFile") {
        try await OutputValidatorTests().testFirstPTSExactZeroForWellFormedFile()
    },
    TestCaseEntry(name: "OutputValidatorTests.testWellFormedFileIsPlayable") {
        try await OutputValidatorTests().testWellFormedFileIsPlayable()
    },
    TestCaseEntry(name: "PipelineGuardTests.testHDRTaggedInputIsDetectedByProber") {
        try await PipelineGuardTests().testHDRTaggedInputIsDetectedByProber()
    },
    TestCaseEntry(name: "PipelineGuardTests.testHDRInputRejectedByPipelineRunnerBeforeModelLoad") {
        try await PipelineGuardTests().testHDRInputRejectedByPipelineRunnerBeforeModelLoad()
    },
    TestCaseEntry(name: "CLISubprocessTests.testSIGINTDuringRunProducesExitThreeAndNoLeftoverFiles") {
        try CLISubprocessTests().testSIGINTDuringRunProducesExitThreeAndNoLeftoverFiles()
    },
    TestCaseEntry(name: "CLISubprocessTests.testIPCProbeStartProgressComplete") {
        try CLISubprocessTests().testIPCProbeStartProgressComplete()
    },
    TestCaseEntry(name: "CLISubprocessTests.testIPCStartThenCancelMidRunProducesCancelledEventAndNoPartial") {
        try CLISubprocessTests().testIPCStartThenCancelMidRunProducesCancelledEventAndNoPartial()
    },
    TestCaseEntry(name: "CLISubprocessTests.testIPCPingPong") {
        try CLISubprocessTests().testIPCPingPong()
    },
    TestCaseEntry(name: "CLISubprocessTests.testIPCMalformedFrameProducesErrorAndExitTwo") {
        try CLISubprocessTests().testIPCMalformedFrameProducesErrorAndExitTwo()
    },
    TestCaseEntry(name: "CLISubprocessTests.testIPCCancelAfterFinalizeCommitIsIgnoredWithWarningAndJobCompletes") {
        try CLISubprocessTests().testIPCCancelAfterFinalizeCommitIsIgnoredWithWarningAndJobCompletes()
    },
    TestCaseEntry(name: "IPCValidationTests.testStartWithFps60IsRejectedAsInvalidSettings") {
        try IPCValidationTests().testStartWithFps60IsRejectedAsInvalidSettings()
    },
    TestCaseEntry(name: "IPCValidationTests.testStartWithNonFiniteSmoothingIsRejectedWithStructuredError") {
        try IPCValidationTests().testStartWithNonFiniteSmoothingIsRejectedWithStructuredError()
    },
    TestCaseEntry(name: "IPCValidationTests.testPingWithUnsupportedVersionIsRejected") {
        try IPCValidationTests().testPingWithUnsupportedVersionIsRejected()
    },
    TestCaseEntry(name: "IPCValidationTests.testCancelWithUnknownJobIdProducesWarningNotError") {
        try IPCValidationTests().testCancelWithUnknownJobIdProducesWarningNotError()
    },
    TestCaseEntry(name: "FixtureSizeTests.testParseSizeArgumentAcceptsWidthXHeight") {
        FixtureSizeTests().testParseSizeArgumentAcceptsWidthXHeight()
    },
    TestCaseEntry(name: "FixtureSizeTests.testParseSizeArgumentRejectsMalformedInput") {
        FixtureSizeTests().testParseSizeArgumentRejectsMalformedInput()
    },
    TestCaseEntry(name: "FixtureSizeTests.testWithSizeOverridesOnlyWidthAndHeight") {
        FixtureSizeTests().testWithSizeOverridesOnlyWidthAndHeight()
    }
]

// 이 러너 자체는 엔진 소스가 아니라 테스트 도구이므로 print 사용이 허용된다 (stdout-purity 린트는
// Sources/{IPCProtocol,MediaIO,ModelRuntime,PostProcessing,DepthPipeline}만 검사한다).
print("DepthEngineTests 러너 시작 (\(allTests.count)개 테스트) — swift test 대체 (L-004, XCTest 미탑재 환경)")

var passCount = 0
var failCount = 0

for entry in allTests {
    let recorder = FailureRecorder()
    CurrentRecorder.recorder = recorder
    var thrown: Error?

    do {
        try await entry.run()
    } catch {
        thrown = error
    }
    CurrentRecorder.recorder = nil

    if recorder.failures.isEmpty && thrown == nil {
        print("PASS  \(entry.name)")
        passCount += 1
    } else {
        print("FAIL  \(entry.name)")
        for failure in recorder.failures {
            print("      - \(failure)")
        }
        if let thrown {
            print("      - 처리되지 않은 오류: \(thrown)")
        }
        failCount += 1
    }
}

print("---")
print("총 \(allTests.count)개 중 \(passCount)개 통과, \(failCount)개 실패")
exit(failCount == 0 ? 0 : 1)
