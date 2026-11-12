
# Package each lab's scripts. Labs without a scripts/ directory (the
# playground and the MCQ labs) still need an archive, because the jumphost
# always downloads one before it creates the cluster.
find /usr/src/app/assets/exams -mindepth 2 -maxdepth 2 -type d | while read exam_dir; do
    cd "$exam_dir" || continue
    echo "Creating tar archive for $exam_dir"
    mkdir -p scripts
    tar -czf assets.tar.gz scripts/
    rm -rf scripts/
    cd - > /dev/null
done

echo "Assets created"

# Start the application
node src/app.js