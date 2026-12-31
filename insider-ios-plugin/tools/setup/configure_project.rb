#!/usr/bin/env ruby
# Insider push integration: Xcode project configuration.
#
# Edits the .xcodeproj so the partner does not have to click through Xcode:
#   configure      Create the Notification Service / Content extension targets (if missing), embed
#                  them in the app, write entitlements (push + App Group), add background modes and
#                  the insider<partner> URL scheme to the app Info.plist, register the Insider source
#                  files, and (SPM) add the Insider-iOS-SDK package to the app target.
#   add-file       Register one source file with a target (no-op when a synchronized folder covers it).
#   link-carthage  Link and embed the Carthage-built Insider xcframeworks.
#
# Every step is idempotent: re-running never duplicates targets, files, or settings.
# Requires the xcodeproj gem (ships with CocoaPods): gem install xcodeproj

require 'optparse'
require 'fileutils'
begin
  require 'xcodeproj'
rescue LoadError
  abort 'ERROR: the xcodeproj gem is missing. Install it with: gem install xcodeproj'
end

SPM_URL = 'https://github.com/useinsider/Insider-iOS-SDK'.freeze
SPM_PRODUCTS = %w[InsiderMobile InsiderMobileAdvancedNotification].freeze
BACKGROUND_MODES = %w[remote-notification location processing].freeze
EMBED_EXTENSIONS_SPEC = '13' # PBXCopyFilesBuildPhase dstSubfolderSpec for PlugIns
EMBED_FRAMEWORKS_SPEC = '10'

def say(msg)
  puts "  • #{msg}"
end

options = {
  service_target: 'NotificationService',
  content_target: 'NotificationContent'
}
command = ARGV.shift
OptionParser.new do |o|
  o.on('--project PATH') { |v| options[:project] = v }
  o.on('--app-target NAME') { |v| options[:app_target] = v }
  o.on('--service-target NAME') { |v| options[:service_target] = v }
  o.on('--content-target NAME') { |v| options[:content_target] = v }
  o.on('--app-group ID') { |v| options[:app_group] = v }
  o.on('--partner NAME') { |v| options[:partner] = v }
  o.on('--package-manager PM') { |v| options[:package_manager] = v.downcase }
  o.on('--target NAME') { |v| options[:target] = v }
  o.on('--file PATH') { |v| options[:file] = v }
end.parse!(ARGV)

abort "Usage: configure_project.rb configure|add-file|link-carthage --project X.xcodeproj ..." unless %w[configure add-file link-carthage].include?(command)
abort 'ERROR: --project must point to an .xcodeproj' unless options[:project]&.end_with?('.xcodeproj') && File.directory?(options[:project])

PROJECT_PATH = File.expand_path(options[:project])
ROOT = File.dirname(PROJECT_PATH)
project = Xcodeproj::Project.open(PROJECT_PATH)

# --- Helpers ------------------------------------------------------------------------------

def find_target!(project, name)
  project.native_targets.find { |t| t.name == name } || abort("ERROR: target '#{name}' not found. Targets: #{project.native_targets.map(&:name).join(', ')}")
end

# Resolved build setting: target Debug config first, then project config.
def setting(project, target, key)
  target.build_configurations.map { |c| c.build_settings[key] }.compact.first ||
    project.build_configurations.map { |c| c.build_settings[key] }.compact.first
end

def expand(path)
  path.to_s.sub('$(SRCROOT)/', '').sub('$(PROJECT_DIR)/', '')
end

def rel(path)
  path.sub("#{ROOT}/", '')
end

# Synchronized folder of `target` that contains `abs_path`, if any.
def synced_group_for(target, abs_path)
  return nil unless target.respond_to?(:file_system_synchronized_groups)
  target.file_system_synchronized_groups.find do |g|
    dir = File.join(ROOT, g.path.to_s)
    abs_path.start_with?("#{dir}/")
  end
end

# Directory that holds the app's sources.
def app_source_dir(target)
  if target.respond_to?(:file_system_synchronized_groups) && (g = target.file_system_synchronized_groups.first)
    return File.join(ROOT, g.path)
  end
  ref = target.source_build_phase.files_references.compact.find { |r| r.path.to_s.end_with?('.swift') }
  ref ? File.dirname(ref.real_path.to_s) : File.join(ROOT, target.name)
end

# PBXGroup whose on-disk location is `dir`, created under the main group if needed.
def group_for_dir(project, dir)
  project.main_group.recursive_children.grep(Xcodeproj::Project::Object::PBXGroup).find do |g|
    g.real_path.to_s == dir
  rescue StandardError
    false
  end || project.main_group.new_group(File.basename(dir), rel(dir))
end

def referenced?(target, abs_path, phase)
  phase.files_references.compact.any? { |r| r.real_path.to_s == abs_path } ||
    synced_group_for(target, abs_path)
end

# Adds a file reference (and optionally a build file) for `abs_path`.
# phase: :sources, :resources, or nil (reference only, e.g. Info.plist / entitlements).
def register(project, target, abs_path, phase)
  return false if synced_group_for(target, abs_path)
  group = group_for_dir(project, File.dirname(abs_path))
  ref = group.files.find { |f| f.real_path.to_s == abs_path } || group.new_reference(File.basename(abs_path))
  case phase
  when :sources
    return false if referenced?(target, abs_path, target.source_build_phase)
    target.source_build_phase.add_file_reference(ref, true)
  when :resources
    return false if referenced?(target, abs_path, target.resources_build_phase)
    target.resources_build_phase.add_file_reference(ref, true)
  end
  true
end

def read_plist(path)
  File.exist?(path) ? Xcodeproj::Plist.read_from_path(path) : {}
end

def write_plist(path, hash)
  FileUtils.mkdir_p(File.dirname(path))
  Xcodeproj::Plist.write_to_path(hash, path)
end

def ensure_app_group(path, app_group, push: false)
  plist = read_plist(path)
  groups = Array(plist['com.apple.security.application-groups'])
  groups << app_group unless groups.include?(app_group)
  plist['com.apple.security.application-groups'] = groups
  plist['aps-environment'] ||= 'development' if push
  write_plist(path, plist)
end

def set_all(target, key, value)
  target.build_configurations.each { |c| c.build_settings[key] = value }
end

# --- configure ----------------------------------------------------------------------------

def create_extension(project, app, name, deployment)
  ext = project.new_target(:app_extension, name, :ios, deployment, nil, :swift)
  app_bundle = setting(project, app, 'PRODUCT_BUNDLE_IDENTIFIER') || 'com.example.app'
  copied = %w[DEVELOPMENT_TEAM CODE_SIGN_STYLE MARKETING_VERSION CURRENT_PROJECT_VERSION SWIFT_VERSION TARGETED_DEVICE_FAMILY]
  ext.build_configurations.each do |c|
    app_config = app.build_configurations.find { |ac| ac.name == c.name } || app.build_configurations.first
    copied.each { |k| c.build_settings[k] = app_config.build_settings[k] if app_config&.build_settings&.key?(k) }
    c.build_settings['SWIFT_VERSION'] ||= '5.0'
    c.build_settings['CODE_SIGN_STYLE'] ||= 'Automatic'
    c.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = "#{app_bundle}.#{name}"
    c.build_settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
    c.build_settings['INFOPLIST_FILE'] = "#{name}/Info.plist"
    c.build_settings['GENERATE_INFOPLIST_FILE'] = 'YES'
    c.build_settings['INFOPLIST_KEY_CFBundleDisplayName'] = name
    c.build_settings['CODE_SIGN_ENTITLEMENTS'] = "#{name}/#{name}.entitlements"
    c.build_settings['SKIP_INSTALL'] = 'YES'
    c.build_settings['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
  end
  ext
end

def embed_extension(app, ext)
  phase = app.copy_files_build_phases.find { |p| p.dst_subfolder_spec == EMBED_EXTENSIONS_SPEC } ||
          app.new_copy_files_build_phase('Embed Foundation Extensions').tap { |p| p.symbol_dst_subfolder_spec = :plug_ins }
  unless phase.files_references.include?(ext.product_reference)
    phase.add_file_reference(ext.product_reference, true).settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
  end
  app.add_dependency(ext) unless app.dependencies.any? { |d| d.target == ext }
end

def base_extension_plist(kind)
  point = kind == :service ? 'com.apple.usernotifications.service' : 'com.apple.usernotifications.content-extension'
  ext = { 'NSExtensionPointIdentifier' => point }
  if kind == :service
    ext['NSExtensionPrincipalClass'] = '$(PRODUCT_MODULE_NAME).NotificationService'
  else
    ext['NSExtensionMainStoryboard'] = 'InsiderInterface'
    ext['NSExtensionAttributes'] = { 'UNNotificationExtensionCategory' => 'insider_int_push' }
  end
  { 'NSExtension' => ext }
end

def configure(project, o)
  %i[app_target app_group partner package_manager].each { |k| abort "ERROR: --#{k.to_s.tr('_', '-')} is required" unless o[k] }
  abort "ERROR: --app-group must start with 'group.'" unless o[:app_group].start_with?('group.')
  pm = o[:package_manager]
  abort 'ERROR: --package-manager must be spm, cocoapods or carthage' unless %w[spm cocoapods carthage].include?(pm)

  app = find_target!(project, o[:app_target])
  deployment = setting(project, app, 'IPHONEOS_DEPLOYMENT_TARGET') || '15.0'
  puts "Configuring #{File.basename(PROJECT_PATH)} (app target: #{app.name}, iOS #{deployment})"

  # Extension targets
  { service: o[:service_target], content: o[:content_target] }.each do |kind, name|
    ext = project.native_targets.find { |t| t.name == name }
    if ext
      say "Target #{name} already exists"
    else
      ext = create_extension(project, app, name, deployment)
      say "Created target #{name}"
    end
    embed_extension(app, ext)

    dir = File.join(ROOT, name)
    plist_path = File.join(ROOT, expand(setting(project, ext, 'INFOPLIST_FILE') || "#{name}/Info.plist"))
    unless File.exist?(plist_path)
      write_plist(plist_path, base_extension_plist(kind))
      set_all(ext, 'INFOPLIST_FILE', rel(plist_path))
    end
    register(project, ext, plist_path, nil)

    ent_setting = setting(project, ext, 'CODE_SIGN_ENTITLEMENTS')
    ent_path = File.join(ROOT, expand(ent_setting || "#{name}/#{name}.entitlements"))
    ensure_app_group(ent_path, o[:app_group])
    set_all(ext, 'CODE_SIGN_ENTITLEMENTS', rel(ent_path)) unless ent_setting
    register(project, ext, ent_path, nil)
    say "#{name}: App Group #{o[:app_group]} in #{rel(ent_path)}"

    # Source files scaffold.sh writes into this folder.
    swift = File.join(dir, kind == :service ? 'NotificationService.swift' : 'NotificationViewController.swift')
    register(project, ext, swift, :sources)
    if kind == :content && pm != 'cocoapods'
      register(project, ext, File.join(dir, 'InsiderInterface.storyboard'), :resources)
    end
  end

  # App entitlements: push + App Group
  app_dir = app_source_dir(app)
  ent_setting = setting(project, app, 'CODE_SIGN_ENTITLEMENTS')
  ent_path = ent_setting ? File.join(ROOT, expand(ent_setting)) : File.join(app_dir, "#{app.name}.entitlements")
  ensure_app_group(ent_path, o[:app_group], push: true)
  set_all(app, 'CODE_SIGN_ENTITLEMENTS', rel(ent_path)) unless ent_setting
  register(project, app, ent_path, nil)
  say "#{app.name}: Push Notifications + App Group in #{rel(ent_path)}"

  # App Info.plist: background modes + URL scheme
  plist_setting = setting(project, app, 'INFOPLIST_FILE')
  plist_path = plist_setting ? File.join(ROOT, expand(plist_setting)) : File.join(app_dir, 'Info.plist')
  info = read_plist(plist_path)
  modes = Array(info['UIBackgroundModes'])
  BACKGROUND_MODES.each { |m| modes << m unless modes.include?(m) }
  info['UIBackgroundModes'] = modes
  scheme = "insider#{o[:partner]}"
  url_types = Array(info['CFBundleURLTypes'])
  unless url_types.any? { |t| Array(t['CFBundleURLSchemes']).include?(scheme) }
    url_types << { 'CFBundleURLSchemes' => [scheme] }
  end
  info['CFBundleURLTypes'] = url_types
  write_plist(plist_path, info)
  unless plist_setting
    set_all(app, 'INFOPLIST_FILE', rel(plist_path))
    # Inside a synchronized folder the plist must be excluded from Copy Bundle Resources.
    if (group = synced_group_for(app, plist_path))
      exc = group.exceptions.find { |e| e.respond_to?(:target) && e.target == app }
      unless exc
        exc = project.new(Xcodeproj::Project::Object::PBXFileSystemSynchronizedBuildFileExceptionSet)
        exc.target = app
        exc.membership_exceptions = []
        group.exceptions << exc
      end
      name = plist_path.sub("#{File.join(ROOT, group.path)}/", '')
      exc.membership_exceptions = (Array(exc.membership_exceptions) + [name]).uniq
    end
  end
  register(project, app, plist_path, nil)
  say "#{app.name}: background modes #{BACKGROUND_MODES.join(', ')} and URL scheme #{scheme} in #{rel(plist_path)}"

  # SPM package
  if pm == 'spm'
    pkg = project.root_object.package_references.find { |p| p.respond_to?(:repositoryURL) && p.repositoryURL.to_s.chomp('.git') == SPM_URL }
    unless pkg
      pkg = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
      pkg.repositoryURL = SPM_URL
      pkg.requirement = { 'kind' => 'upToNextMajorVersion', 'minimumVersion' => '2.0.0' }
      project.root_object.package_references << pkg
    end
    SPM_PRODUCTS.each do |product|
      next if app.package_product_dependencies.any? { |d| d.product_name == product }
      dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
      dep.package = pkg
      dep.product_name = product
      app.package_product_dependencies << dep
      bf = project.new(Xcodeproj::Project::Object::PBXBuildFile)
      bf.product_ref = dep
      app.frameworks_build_phase.files << bf
    end
    say "#{app.name}: SPM package #{SPM_URL} (#{SPM_PRODUCTS.join(', ')})"
  end

  project.save
  puts 'Project saved.'
end

# --- add-file -----------------------------------------------------------------------------

def add_file(project, o)
  abort 'ERROR: --target and --file are required' unless o[:target] && o[:file]
  target = find_target!(project, o[:target])
  path = File.expand_path(o[:file])
  abort "ERROR: #{path} does not exist" unless File.exist?(path)
  phase = path.end_with?('.swift') ? :sources : :resources
  if register(project, target, path, phase)
    project.save
    say "Added #{rel(path)} to #{target.name}"
  else
    say "#{rel(path)} is already part of #{target.name}"
  end
end

# --- link-carthage ------------------------------------------------------------------------

def link_carthage(project, o)
  abort 'ERROR: --app-target is required' unless o[:app_target]
  links = {
    o[:app_target] => ['InsiderMobile'],
    o[:service_target] => ['InsiderMobileAdvancedNotification'],
    o[:content_target] => ['InsiderMobileAdvancedNotification']
  }
  frameworks_group = project.frameworks_group
  links.each do |target_name, frameworks|
    target = find_target!(project, target_name)
    embed = target.copy_files_build_phases.find { |p| p.dst_subfolder_spec == EMBED_FRAMEWORKS_SPEC } ||
            target.new_copy_files_build_phase('Embed Frameworks').tap { |p| p.symbol_dst_subfolder_spec = :frameworks }
    frameworks.each do |fw|
      path = File.join(ROOT, 'Carthage', 'Build', "#{fw}.xcframework")
      abort "ERROR: #{rel(path)} not found. Run: carthage update --use-xcframeworks --platform iOS" unless File.directory?(path)
      ref = frameworks_group.files.find { |f| f.real_path.to_s == path } || frameworks_group.new_reference(rel(path), :project)
      target.frameworks_build_phase.add_file_reference(ref, true)
      unless embed.files_references.include?(ref)
        embed.add_file_reference(ref, true).settings = { 'ATTRIBUTES' => %w[CodeSignOnCopy RemoveHeadersOnCopy] }
      end
      say "#{target.name}: linked and embedded #{fw}.xcframework"
    end
  end
  project.save
  puts 'Project saved.'
end

case command
when 'configure' then configure(project, options)
when 'add-file' then add_file(project, options)
when 'link-carthage' then link_carthage(project, options)
end
