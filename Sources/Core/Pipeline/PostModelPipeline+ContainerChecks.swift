import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// The Dockerfile, entrypoint and Compose stages, in order: each reads the text the user will see and
    /// leaves at most one note, and each leaves the others' topics alone. One chain, so `review` stays the
    /// list of stage families rather than of every container stage.
    static func checkContainers(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        let built = await checkDockerfile(review, messages: messages, trace: &trace)
        let started = await checkEntrypoints(built, messages: messages, trace: &trace)
        let composed = await checkCompose(started, messages: messages, trace: &trace)
        let merged = await checkComposeMerge(composed, messages: messages, trace: &trace)
        let commanded = await checkComposeCommands(merged, messages: messages, trace: &trace)
        let healthChecked = await checkHealthchecks(commanded, messages: messages, trace: &trace)
        let volumeChecked = await checkVolumes(healthChecked, messages: messages, trace: &trace)
        let secretChecked = await checkSecrets(volumeChecked, messages: messages, trace: &trace)
        let profileChecked = await checkProfiles(secretChecked, messages: messages, trace: &trace)
        let dependsOnChecked = await checkDependsOn(profileChecked, messages: messages, trace: &trace)
        let restartChecked = await checkRestartPolicies(dependsOnChecked, messages: messages, trace: &trace)
        let stopChecked = await checkStops(restartChecked, messages: messages, trace: &trace)
        let networkChecked = await checkNetworks(stopChecked, messages: messages, trace: &trace)
        let publishChecked = await checkPublishing(networkChecked, messages: messages, trace: &trace)
        let buildChecked = await checkBuilds(publishChecked, messages: messages, trace: &trace)
        let envFileChecked = await checkEnvFiles(buildChecked, messages: messages, trace: &trace)
        let projectChecked = await checkProjects(envFileChecked, messages: messages, trace: &trace)
        let includeChecked = await checkIncludes(projectChecked, messages: messages, trace: &trace)
        let extendsChecked = await checkExtends(includeChecked, messages: messages, trace: &trace)
        let resourcesChecked = await checkResources(extendsChecked, messages: messages, trace: &trace)
        let loggingChecked = await checkLogging(resourcesChecked, messages: messages, trace: &trace)
        let hardeningChecked = await checkHardening(loggingChecked, messages: messages, trace: &trace)
        let kernelChecked = await checkKernel(hardeningChecked, messages: messages, trace: &trace)
        let namespaceChecked = await checkNamespaces(kernelChecked, messages: messages, trace: &trace)
        return await checkHooks(namespaceChecked, messages: messages, trace: &trace)
    }
}
