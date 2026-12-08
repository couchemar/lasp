interface User {
  name: string;
  age: number;
  admin: boolean;
}

type Handler = (user: User) => void;

const handlers: Handler[] = [];

export function register(handler: Handler): void {
  handlers.push(handler);
}

function describe(user: User): string {
  return user.name + " (" + user.age + ")";
}

function isAdult(user: User): boolean {
  return user.age >= 18;
}

let total: number = 0;
