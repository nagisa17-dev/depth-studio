#!/usr/bin/env swift
// .mlpackage를 .mlmodelc로 컴파일하는 단일 파일 Swift 스크립트 — Xcode/coremlcompiler 없는 CLT 환경용 (L-001)
import Foundation
import CoreML

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("사용법: swift compile-model.swift <src.mlpackage> <dest.mlmodelc>\n".utf8))
    exit(2)
}

let srcURL = URL(fileURLWithPath: arguments[1])
let destURL = URL(fileURLWithPath: arguments[2])

guard FileManager.default.fileExists(atPath: srcURL.path) else {
    FileHandle.standardError.write(Data("오류: 소스가 없음: \(srcURL.path)\n".utf8))
    exit(1)
}

let semaphore = DispatchSemaphore(value: 0)
var compiledURL: URL?
var compileError: Error?

// top-level async는 `swift file.swift` 단일 스크립트 실행에서 불안정하므로
// completion-handler + DispatchSemaphore로 동기 대기한다 (L-001).
MLModel.compileModel(at: srcURL) { result in
    switch result {
    case .success(let url):
        compiledURL = url
    case .failure(let error):
        compileError = error
    }
    semaphore.signal()
}
semaphore.wait()

if let compileError {
    FileHandle.standardError.write(Data("오류: 모델 컴파일 실패: \(compileError)\n".utf8))
    exit(1)
}
guard let compiledURL else {
    FileHandle.standardError.write(Data("오류: 컴파일 결과 URL을 받지 못함\n".utf8))
    exit(1)
}

do {
    if FileManager.default.fileExists(atPath: destURL.path) {
        try FileManager.default.removeItem(at: destURL)
    }
    try FileManager.default.createDirectory(
        at: destURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try FileManager.default.copyItem(at: compiledURL, to: destURL)
} catch {
    FileHandle.standardError.write(Data("오류: 컴파일 결과 복사 실패: \(error)\n".utf8))
    exit(1)
}

// 정상성 검사 — computeUnits .all로 한 번 로드해 입출력 feature 이름을 stderr에 출력한다.
do {
    let config = MLModelConfiguration()
    config.computeUnits = .all
    let model = try MLModel(contentsOf: destURL, configuration: config)
    let description = model.modelDescription
    let inputNames = description.inputDescriptionsByName.keys.sorted().joined(separator: ", ")
    let outputNames = description.outputDescriptionsByName.keys.sorted().joined(separator: ", ")
    FileHandle.standardError.write(Data("모델 로드 성공: \(destURL.path)\n".utf8))
    FileHandle.standardError.write(Data("입력 feature: \(inputNames)\n".utf8))
    FileHandle.standardError.write(Data("출력 feature: \(outputNames)\n".utf8))
} catch {
    FileHandle.standardError.write(Data("오류: 컴파일된 모델 로드 실패: \(error)\n".utf8))
    exit(1)
}
