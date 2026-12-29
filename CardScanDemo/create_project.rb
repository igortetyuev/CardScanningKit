require 'xcodeproj'
require 'fileutils'

root = File.expand_path('..', __dir__)
demo_root = File.expand_path(__dir__)
project_path = File.join(demo_root, 'CardScanDemo.xcodeproj')
FileUtils.rm_rf(project_path) if File.exist?(project_path)

project = Xcodeproj::Project.new(project_path)
target = project.new_target(:application, 'CardScanDemo', :ios, '18.0')

app_group = project.main_group.new_group('CardScanDemo', 'CardScanDemo')
source_refs = ['CardScanDemoApp.swift', 'ContentView.swift'].map do |name|
  app_group.new_file(name)
end
target.add_file_references(source_refs)
app_group.new_file('Info.plist')

# The SwiftPM package lives at the repository root, one level above this
# generated demo project directory.
package_ref = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package_ref.relative_path = '..'
project.root_object.package_references << package_ref

product_dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
product_dep.product_name = 'CardScanningKit'
product_dep.package = package_ref
target.package_product_dependencies << product_dep

build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
build_file.product_ref = product_dep
target.frameworks_build_phase.files << build_file

target.build_configurations.each do |config|
  config.build_settings.merge!({
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.businesscard.CardScanDemo',
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'INFOPLIST_FILE' => 'CardScanDemo/Info.plist',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'INFOPLIST_KEY_UIApplicationSceneManifest_Generation' => 'YES',
    'INFOPLIST_KEY_UILaunchScreen_Generation' => 'YES',
    'IPHONEOS_DEPLOYMENT_TARGET' => '18.0',
    'SDKROOT' => 'iphoneos',
    'SUPPORTED_PLATFORMS' => 'iphoneos iphonesimulator',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'SWIFT_VERSION' => '5.0',
    'SWIFT_DEFAULT_ACTOR_ISOLATION' => 'MainActor',
    'SWIFT_APPROACHABLE_CONCURRENCY' => 'YES',
    'CODE_SIGN_STYLE' => 'Automatic',
    'DEVELOPMENT_TEAM' => '',
    'ASSETCATALOG_COMPILER_APPICON_NAME' => '',
    'ENABLE_USER_SCRIPT_SANDBOXING' => 'NO',
  })
end

project.build_configurations.each do |config|
  config.build_settings['SWIFT_VERSION'] = '5.0'
end

project.save

scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(target, nil, launch_target: true)
scheme.save_as(project_path, 'CardScanDemo', true)
puts "created #{project_path}"
