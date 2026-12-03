fn outer(a: i32) i32 {
    if a > 0 {
        return inner(a);
    }
    return 0;
}

fn other() void {}