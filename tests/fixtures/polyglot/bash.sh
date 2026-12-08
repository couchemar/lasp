greet() { echo hi; }
x = 1
if true; then
  echo ok
fi
cat <<EOF
hello
EOF
exec python3 - "$x" <<'PY'
print(1)
PY
tar -czf out.tgz src
cat <<-END
	indented
	END
