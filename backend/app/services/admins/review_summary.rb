module Admins
  # History is a timeline of public scores, not a way to read old drafts.
  # Only the appealed submission can supply previous text or photo controls.
  class ReviewSummary
    attr_reader :history, :original, :text, :previous_text, :changes

    def initialize(review)
      @review = review
      @text = review.read(review.content, "text")
      @history = []
      @changes = []
      return unless review.direction == 1 && review.control["edits"] == 1

      @history = review.control.fetch("history", []).filter_map do |entry|
        next unless previously_public?(entry)
        entry.slice("published_at", "rating")
      end
      return unless appeal_changed?

      prior = review.appealed_version
      return unless previously_public?(prior)
      @previous_text = review.read(prior["content"], "text", prior["version"])
      @original = prior
      @changes << "评分" if @original["rating"] != review.rating
      @changes << "文字" if @previous_text != @text
      @changes << "图片" if @original["photos"].pluck("id") != review.current.fetch("photos").pluck("id")
      @history.clear if @changes.empty?
    rescue Patients::Denied
      raise unless prior
      @original = nil
    end

    def appeal_changed?
      @review.appeal && @review.appeal["version"] != @review.version
    end

    def missing?
      @review.appeal && (!@review.appealed_version || (appeal_changed? && !original))
    end

    private

    def previously_public?(entry)
      return false unless entry.is_a?(Hash) && entry["result"] == 1 && entry["published_at"].present? &&
        entry["version"].is_a?(Integer) && entry["version"].between?(1, @review.version - 1) &&
        entry["rating"].in?(1..5) && entry["photos"].is_a?(Array)
      last = @review.control.fetch("moderation", []).reverse.find { |event| event["version"] == entry["version"] }
      last.nil? || last["action"] == "restored"
    end
  end
end
