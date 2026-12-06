@{
    # CI fails on Error only. Warnings are shown in the log, cleanup can happen step by step.
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # module convention: Write-RelaxedIT writes to console + log on purpose (see AGENT.md)
        'PSAvoidUsingWriteHost',
        # function names like RelaxedIT.3rdParty.Update are the public API
        'PSUseApprovedVerbs',
        'PSUseSingularNouns',
        # installer / chocolatey bootstrap downloads and runs scripts on purpose
        'PSAvoidUsingInvokeExpression'
    )
}
