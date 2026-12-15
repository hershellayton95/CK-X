#!/bin/sh
set -e

# Package each lab's scripts. Labs without a scripts/ directory (the
# playground and the MCQ labs) still need an archive, because the jumphost
# always downloads one before it creates the cluster.
#
# On restart the writable layer no longer has scripts/ (it was removed on the
# first run), so keep the existing assets.tar.gz instead of replacing it with
# an empty archive.
find /usr/src/app/assets/exams -mindepth 2 -maxdepth 2 -type d | while IFS= read -r exam_dir; do
    (
        cd "$exam_dir"
        if [ -d scripts ]; then
            echo "Creating tar archive for $exam_dir"
            tar -czf assets.tar.gz scripts/
            rm -rf scripts/
        elif [ ! -f assets.tar.gz ]; then
            echo "Creating empty tar archive for $exam_dir"
            mkdir -p scripts
            tar -czf assets.tar.gz scripts/
            rmdir scripts
        fi
    )
done

echo "Assets created"

# Start the application
node src/app.js