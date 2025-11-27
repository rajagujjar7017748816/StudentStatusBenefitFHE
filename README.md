# Student Status Check · Zama FHEVM

> Private student-status verification: activate a benefit or discount without ever revealing which university you attend.

This project demonstrates how to perform **encrypted eligibility checks** on Ethereum using **Zama's fhEVM**. A university or platform operator publishes an **encrypted whitelist of allowed university codes**, and students submit their **own university code in encrypted form**. The smart contract evaluates eligibility entirely on encrypted data and exposes **only a single public boolean flag**:

* `true` → this address is recognized as a student
* `false` → not in the current whitelist

The university identifier itself is never revealed on‑chain, and the contract cannot infer which institution a user belongs to.

Built for the **Zama Developer Program**, inspired by previous winners like privacy‑preserving games, lending protocols, ratings platforms, and payroll systems — but focused purely on **binary eligibility** instead of amounts, scores, or balances.

---

## 1. Concept & Motivation

Many web2 platforms offer student perks (discounts, higher quotas, free plans), but the verification flow usually leaks sensitive details:

* the exact university name
* email domain or student ID
* sometimes full documents or screenshots

On blockchains this is even worse: any cleartext verification data would stay public forever.

**Goal:** allow a dApp to check **“is this user a verified student?”** without ever learning **“which university?”**.

We achieve this via **Fully Homomorphic Encryption (FHE)**:

* The **university registry** (off‑chain) assigns a numeric `uint16` code to each university.
* The **admin** encrypts 1–3 allowed codes and stores them as an **encrypted whitelist** in the smart contract.
* Each **student** encrypts their own university code in the browser and submits only ciphertext.
* The contract compares encrypted values using fhEVM and exposes **only the final `ebool`** as public‑decryptable.

The result is a clean “yes/no” verdict for benefits, without revealing the underlying institution.

---

## 2. Eligibility Model (“how the benefit is decided”)

The logic is intentionally simple and auditable:

* Each university is represented by a `uint16` code, defined off‑chain.
* The admin configures **up to three allowed codes**:

  * `uni1`, `uni2`, `uni3` (each may also be `0` to disable the slot).
* A user qualifies as **student** if their encrypted code equals any of these three values.

In Solidity (conceptually, ignoring encryption wrappers):

```solidity
eligible = (code == uni1) || (code == uni2) || (code == uni3);
```

On‑chain this runs entirely on encrypted types:

* `euint16` for codes
* `ebool` for comparison results and final eligibility flag

The contract uses:

* `FHE.eq(eCode, eUniX)` → encrypted equality checks
* `FHE.or(...)` → homomorphic OR between encrypted booleans

Only the resulting `eEligible` is made **publicly decryptable**. The user’s encrypted university code remains private and can only be decrypted by the user via **signed `userDecrypt`** in the Relayer SDK, if they want to introspect their own data.

**There is no numeric “payout” or amount to compute.** The “win” in this project is toggling the eligibility flag to `true`, so downstream contracts or off‑chain services can gate benefits based on a single public boolean.

---

## 3. FHE Data Flow

High‑level architecture:

```text
User Browser           Relayer SDK             Smart Contract
─────────────         ────────────            ───────────────
[1] enter code  ──▶  createEncryptedInput ─▶  FHE.fromExternal
                    (add16(university))      (ingest euint16)

[2] tx submit   ──▶  submitStudentStatus  ─▶  FHE.eq / FHE.or
                                                │
                                                ▼
                                           eEligible (ebool)

[3] publicDecrypt ◀─ relayer.publicDecrypt ◀─ FHE.makePubliclyDecryptable
      (anyone)            (handle)                 (eEligible)
```

### 3.1 On the frontend

1. The student types a numeric **university code**.
2. The app calls `relayer.createEncryptedInput(contractAddress, userAddress)`.
3. It encodes the code as `uint16` via `add16(code)` and calls `encrypt()`.
4. The resulting handle and proof are sent to the contract via `submitStudentStatus(handle, proof)`.

### 3.2 On the contract

1. `FHE.fromExternal` transforms the external handle into an internal `euint16`.
2. `FHE.allowThis` and `FHE.allow` grant the contract and the user access to that ciphertext.
3. The encrypted code is compared against `eUni1`, `eUni2`, `eUni3` with `FHE.eq`.
4. The OR of these booleans becomes `eEligible`.
5. `FHE.makePubliclyDecryptable(eEligible)` marks the result as public.

### 3.3 On the Relayer / clients

* Anyone can call `publicDecrypt(handle)` on the eligibility handle and get back a clear `0/1`.
* Only the user can call `userDecrypt` on their **university handle** (with EIP‑712 signing) to see their own code.

This pattern follows the same philosophy as previous Zama builder winners: **the protocol only reveals the minimum detail needed for the use‑case**, keeping everything else encrypted.

---

## 4. User Interface & Usage Guide

The dApp UI is a lightweight, single‑page application split into three main columns:

1. **Connection panel** (left)
2. **Student status check** (center)
3. **Admin encrypted whitelist** (right)

All labels, buttons, and messages are in **English**, while development comments and docs (like this README) may use bilingual notes.

### 4.1 Connection panel

Contains technical status and tools mostly for power users:

* **Addresses**

  * Contract address on Sepolia
  * Owner address
  * Relayer status (connected / not ready)
* **“Connect” / “Disconnect” button**

  * Uses MetaMask / injected provider
  * Ensures the user is on Sepolia (`0xaa36a7`)
* **“Reload state” button**

  * Re-reads application state from the contract (policy + user decision)
* **Event log textarea**

  * Streams debug logs:

    * encryption inputs
    * tx hashes
    * `publicDecrypt` results
    * errors (e.g. “Policy not set”)

This panel is helpful when debugging the Relayer flows or checking that the correct policy has been configured.

### 4.2 Student status panel (center)

This is the main end‑user experience.

**Step 1 – Provide university code**

* Input field: `University code (uint16 – encrypted)`
* Button: **“Encrypt & submit”**

  * Encrypts the code client‑side as `uint16`
  * Sends a transaction to `submitStudentStatus` with the encrypted handle + proof
* Status message:

  * Shows `Student status submitted ✓` after the tx confirms

**Step 2 – Eligibility result**

* Status badge:

  * `Not eligible as student` (default)
  * `Eligible as student` (after successful decrypt)
* Button: **“Refresh”**

  * Calls a helper that:

    * fetches the eligibility handle from the contract
    * runs `relayer.publicDecrypt` on it
    * updates the badge based on the boolean (0/1)

Text below the badge reminds users that:

> The result is a single boolean flag made publicly decryptable via the Relayer. Your university remains private.

There is **no explicit “handles” panel** in the UI – advanced users can still see handles in the log, but the main UX is streamlined for a simple “type code → see yes/no”.

### 4.3 Admin panel (right) – encrypted whitelist

Visible to everyone but **effective only for the owner address** defined in the contract.

Elements:

* **Three numeric inputs**:

  * `University #1` (required)
  * `University #2` (optional)
  * `University #3` (optional)
* Small labels describe that these are `uint16` codes managed by an off‑chain registry.
* Button: **“Encrypt & set policy”**

  * Encrypts the three codes via `add16` calls
  * Sends them to `setStudentPolicy` along with the encrypted proof
  * On success, the UI shows `Policy updated ✓` and a small tag `policy: configured`.

Once this is done, any student whose encrypted code matches `uni1`, `uni2` or `uni3` will receive `true` when their eligibility is decrypted.

### 4.4 Typical flows

#### Student flow

1. Open the dApp in a browser with MetaMask.
2. Click **Connect** and switch to Sepolia if needed.
3. Ask the university / platform for your numeric **university code**.
4. Enter the code and click **Encrypt & submit**.
5. Wait for the transaction to confirm.
6. Click **Refresh** to decrypt your eligibility flag.
7. Use this public boolean as proof of student status in other dApps or off‑chain flows.

#### Admin flow

1. Connect with the **owner wallet**.
2. In “Admin · encrypted whitelist”, fill in up to three university codes.
3. Click **Encrypt & set policy** and wait until the tx confirms.
4. Once the status reads `policy: configured`, the new whitelist is active.

---

## 5. Smart Contract Design

The core contract is `StudentStatusBenefitFHE.sol`.

### 5.1 Key storage

* `eUni1`, `eUni2`, `eUni3` (`euint16`)

  * Encrypted university whitelist
* `policyInitialized` (`bool`)

  * Guard to prevent submissions before policy is set
* `apps[address]` → `StudentApplication`

  * `eUniversityCode` (`euint16`) – encrypted user code
  * `eEligible` (`ebool`) – encrypted eligibility flag
  * `decided` (`bool`) – whether a result has been stored

### 5.2 Core methods

* `setStudentPolicy(externalEuint16 uni1, externalEuint16 uni2, externalEuint16 uni3, bytes proof)`

  * Owner‑only
  * Imports encrypted codes with `FHE.fromExternal`
  * Applies `FHE.allowThis` to each
  * Marks the policy as initialized

* `submitStudentStatus(externalEuint16 encUniversityCode, bytes proof)`

  * Open to any address
  * Requires `policyInitialized == true`
  * Ingests a single encrypted code
  * Grants contract + user access (`FHE.allowThis`, `FHE.allow`)
  * Computes encrypted comparisons and ORs them
  * Stores `eUniversityCode` & `eEligible` in `apps[msg.sender]`
  * Marks `eEligible` as publicly decryptable with `FHE.makePubliclyDecryptable`

### 5.3 View helpers (handles only)

Views never run FHE operations; they only expose opaque handles:

* `getMyHandles()`

  * Returns `(universityCodeHandle, eligibilityHandle, decided)` for `msg.sender`.
* `getEligibilityHandleOf(address)`

  * Publicly exposes someone’s eligibility handle + decided flag.
* `getUniversityHandleOf(address)`

  * Convenience helper to fetch someone’s encrypted university handle (still private without `userDecrypt`).

### 5.4 Access control & privacy boundaries

* **Ownership:** simple `owner` pattern with `onlyOwner` modifier.
* **Ciphertext permissions:**

  * `FHE.allowThis` → contract can keep using stored ciphertexts.
  * `FHE.allow(eCode, msg.sender)` → user can decrypt their own university via signed `userDecrypt`.
* **Public decryption:** only `eEligible` gets `FHE.makePubliclyDecryptable` so that anybody can call `publicDecrypt` on the handle.

---

## 6. Frontend & Relayer Integration

The UI is implemented as a **single `index.html` file** with inline JavaScript.

### 6.1 Tech stack

* **Ethers v6** (ESM from CDN) – wallet and contract interaction.
* **Zama Relayer SDK** – encryption, `publicDecrypt`, and signed `userDecrypt`.
* **MetaMask / injected provider** – user wallets on Sepolia.
* **Plain HTML + CSS** – no build step required; everything runs in the browser.

### 6.2 Network & configuration

* **Network:** Sepolia testnet (`chainId = 11155111`, hex `0xaa36a7`).

* **Contract:** `StudentStatusBenefitFHE` deployed at

  ```text
  0x85548C785FEfE576A23E1cCCa468B393e383b06D
  ```

* **Relayer endpoints:**

  * Default: `https://relayer.testnet.zama.org`
  * Default gateway: `https://gateway.testnet.zama.org`
  * In local setups, a reverse proxy on `https://localhost:3443` can be used to avoid CORS issues.

---

## 7. Running the Project Locally

Even though the frontend is a single HTML file, it must be served over **HTTPS** (or via a special local proxy) so that the Relayer’s WebAssembly workers can run in a secure context.

### 7.1 Prerequisites

* Node.js (any recent LTS is fine)
* MetaMask installed in your browser
* Some Sepolia test ETH for gas

### 7.2 Steps

1. **Clone the repo**

   ```bash
   git clone https://github.com/your-handle/student-status-fhe.git
   cd student-status-fhe
   ```

2. **Serve the frontend**

   One simple option using `serve`:

   ```bash
   npm install -g serve
   serve frontend -l 3033
   ```

   This assumes the file is located at `frontend/index.html`. Adjust the folder name if needed.

3. **Open the app**

   Visit `http://localhost:3033` (or `https://…` if configured) in a browser with MetaMask.

4. **Switch network to Sepolia**

   The app will prompt you to switch the network using `wallet_switchEthereumChain` if you are on a different chain.

5. **Test the flow**

   * As owner: configure three university codes and apply the policy.
   * As student: enter a code that matches one of the whitelisted ones and submit.
   * Use **Refresh** to decrypt and display your eligibility.

> ⚠️ This is an experimental demo. Do **not** use it with real funds or production credentials.

---

## 8. Project Structure

A minimal layout for this project looks like:

```text
student-status-fhe/
├── contracts/
│   └── StudentStatusBenefitFHE.sol   # fhEVM smart contract
├── frontend/
│   └── index.html                    # Single-page UI + Relayer + ethers
├── README.md
└── package.json                      # Optional helper scripts for local hosting
```

You are free to expand this structure (for example, by adding a React/Vite frontend or Hardhat tests), but the core idea is to keep a **small, auditable footprint** focused on the eligibility primitive.

---

## 9. Limitations & Future Work

This prototype focuses on a **single yes/no eligibility flag**. Potential extensions:

* Support for **multiple benefit tiers** (e.g. undergraduate / graduate / alumni) using multiple encrypted flags.
* Multichain deployment on other fhEVM‑enabled networks.
* Integration with **SBTs / attestations** so other dApps can easily read the eligibility flag.
* Optional expiry dates for policies (e.g. academic year‑based whitelists).

---

## 10. Built with Zama fhEVM

This project uses the following Zama components:

* **fhEVM Solidity library** – encrypted types (`euint16`, `ebool`) and operators.
* **Relayer SDK** – encrypted input creation, proof management, and decryption helpers.

Special thanks to the wider Zama community and previous builder‑track projects (GeoGuessr, PayProof, OBOL, Zolymarket, ReviewsMarket, FHEdback and others) for architectural inspiration and patterns around:

* encrypted‑only state machines
* public vs. private result separation
* frontend Relayer integration flows

If you are exploring FHE applications, feel free to fork this repo and adapt the **student eligibility primitive** to your own use‑case.

---

**License:** MIT (or your preferred OSS license).

**Made for the Zama Developer Program · Powered by Fully Homomorphic Encryption**
