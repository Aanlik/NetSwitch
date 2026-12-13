/// Shell fragment for two verified, reversible writes. The caller supplies
/// trusted command lines with all arguments already quoted.
public struct RecoveryPlan {
    public struct Step {
        public let apply: String
        public let verify: String
        public let undo: String
        public let verifyUndo: String

        public init(apply: String, verify: String, undo: String, verifyUndo: String) {
            self.apply = apply
            self.verify = verify
            self.undo = undo
            self.verifyUndo = verifyUndo
        }
    }

    public static func script(steps: [Step], guardTarget: String) -> String {
        var script = """
        completed=0
        rollback() {
          result=$1
          failed=0
          if [ "$result" != 0 ] && [ "$completed" != 0 ]; then

        """
        for (index, step) in steps.enumerated().reversed() {
            script += """
                if [ "$completed" -ge \(index + 1) ]; then
                  if (\(guardTarget)) && (\(step.verifyUndo)); then :
                  elif (\(guardTarget)) && (\(step.undo)) && (\(guardTarget)) && (\(step.verifyUndo)); then :
                  else printf '%s\\n' 'NETSWITCH_RECOVERY_STEP_\(index + 1)' >&2; failed=1
                  fi
                fi

            """
        }
        script += """
            if [ "$failed" = 0 ]; then printf '%s\\n' 'NETSWITCH_RECOVERED' >&2; fi
          fi
        }

        """
        for (index, step) in steps.enumerated() {
            script += """
            (\(guardTarget)) || { echo 'NETSWITCH_TARGET_CHANGED' >&2; exit 1; }
            completed=\(index + 1)
            (\(step.apply)) && (\(guardTarget)) && (\(step.verify)) || { echo 'NETSWITCH_WRITE_STEP_\(index + 1)' >&2; exit 1; }

            """
        }
        // Both writes were verified. The caller still restores the active location.
        return script + "completed=0\n"
    }
}
