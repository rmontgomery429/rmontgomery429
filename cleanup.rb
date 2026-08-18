#!/usr/bin/env ruby
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

require 'date'
require 'fileutils'

TODAYS_DATE     = "%Y-%m-%d"
ARCHIVE_FOLDER  = "Archives"
CLEANUP_FOLDERS = %w[Desktop Downloads Documents]
LOG_FILE        = File.join(Dir.home, "Library", "Logs", "cleanup.log")
LOG_MAX_BYTES   = 1_048_576
LOG_KEEP_LINES  = 2_000

# Cron mails whatever a job writes to stdout or stderr. Routine activity
# therefore goes to the log file and nowhere else -- silence on a healthy run is
# what keeps the mail spool empty. Only log_failure writes to stderr.
def log(message)
  FileUtils.mkdir_p(File.dirname(LOG_FILE))
  stamp = Time.now.strftime("%Y-%m-%d %H:%M:%S")
  File.open(LOG_FILE, "a") { |f| f.puts "#{stamp} #{message}" }
rescue SystemCallError
  # A broken log must not be the thing that turns a healthy run into mail.
  nil
end

# The only path that produces mail.
def log_failure(context, exception = nil)
  message = "cleanup.rb failed while #{context}"
  message += " -- #{exception.class}: #{exception.message}" if exception

  log message
  warn message

  if exception
    trace = exception.backtrace.join("\n")
    log trace
    warn trace
  end
end

def rotate_log!
  return unless File.exist?(LOG_FILE) && File.size(LOG_FILE) > LOG_MAX_BYTES

  tail = File.readlines(LOG_FILE).last(LOG_KEEP_LINES)
  File.open(LOG_FILE, "w") { |f| f.write(tail.join) }
rescue SystemCallError
  nil
end

# macOS sets SF_DATALESS on iCloud files whose contents have been evicted from
# local disk. rename(2) on one returns EDEADLK instead of materializing it, so
# these are left where they are rather than pulled back down from iCloud.
# stat(2) reads the flag without triggering a download.
def dataless_paths(paths)
  return [] if paths.empty?

  output = IO.popen(["stat", "-f", "%Sf|%N", *paths], "r:UTF-8", invalid: :replace, undef: :replace, err: File::NULL, &:read)

  evicted = []
  output.each_line do |line|
    flags, path = line.chomp.split("|", 2)
    next if path.nil?
    evicted << path if flags.split(",").include?("dataless")
  end
  evicted
rescue SystemCallError
  # If stat is unavailable, fall through and let the per-file rescue in
  # cleanup handle any evicted files.
  []
end

def cleanup(folder)
  source_dir = File.join(Dir.home, folder)
  source     = Dir.glob(File.join(source_dir, "*"))
  return if source.empty?

  evicted = dataless_paths(source)
  movable = source - evicted

  log "#{folder}: left #{evicted.length} cloud-evicted item(s) in place" unless evicted.empty?
  return if movable.empty?

  destination = File.join(Dir.home, ARCHIVE_FOLDER, Time.now.strftime(TODAYS_DATE), folder)
  FileUtils.mkdir_p destination

  moved   = 0
  skipped = 0
  movable.each do |path|
    begin
      FileUtils.move path, destination
      moved += 1
    rescue Errno::EDEADLK
      # Evicted between the stat above and now. Leave it.
      skipped += 1
    end
  end

  log "#{folder}: archived #{moved} item(s)" if moved > 0
  log "#{folder}: left #{skipped} unmaterialized item(s) in place" if skipped > 0
end

def compress_archives!(days_threshold = 30)
  archive_base = File.join(Dir.home, ARCHIVE_FOLDER)

  Dir.glob(File.join(archive_base, "*")).sort.each do |archive|
    folder_name = File.basename(archive)

    # Only dated, uncompressed folders are candidates. Everything else --
    # including the already-compressed .tar.gz archives, which are the bulk of
    # this directory -- is skipped silently.
    next unless folder_name =~ /^\d{4}-\d{2}-\d{2}$/

    begin
      archive_date = Date.strptime(folder_name, TODAYS_DATE)
    rescue ArgumentError
      next
    end

    age_in_days = (Date.today - archive_date).to_i
    next unless age_in_days > days_threshold

    tar_file = File.join(archive_base, "#{folder_name}.tar.gz")

    if system("tar", "-czf", tar_file, "-C", archive_base, folder_name)
      FileUtils.rm_rf(archive)
      log "compressed and removed #{archive} (#{age_in_days} days old)"
    else
      # Leave the folder in place and drop the partial tarball so the next run
      # can retry cleanly.
      FileUtils.rm_f(tar_file)
      log_failure "compressing #{archive} -- check permissions and available space"
    end
  end
end

rotate_log!

# Each folder is isolated so a failure in one cannot silently skip the others.
CLEANUP_FOLDERS.each do |folder|
  begin
    cleanup(folder)
  rescue StandardError => e
    log_failure "cleaning #{folder}", e
  end
end

begin
  compress_archives!
rescue StandardError => e
  log_failure "compressing archives", e
end
