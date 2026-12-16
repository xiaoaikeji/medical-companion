module DemoSubmissionGuard
  private

  # Dispatch after the controller's authentication, authorization and resource-loading callbacks.
  def send_action(action, ...)
    return super unless StarterDemo.enabled?
    return super if request.get? || request.head? || demo_read_action?

    reject_demo_submission
  end
end
