# frozen_string_literal: true
# strict: true

module SpinReel
  # Base error class for SpinReel failures.
  class Error < StandardError
  end

  # Raised when an HTTP request has no matching recorded interaction and recording is disallowed.
  class UnhandledRequestError < Error
  end

  # Raised when a cassette JSON file is malformed, unsupported, or has invalid encoded data.
  class CassetteFormatError < Error
  end
end
