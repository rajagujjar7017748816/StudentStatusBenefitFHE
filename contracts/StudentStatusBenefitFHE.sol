// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * StudentStatusBenefitFHE
 *
 * Hidden check of student status for a benefit / discount:
 * - Admin sets an encrypted policy: a whitelist of allowed universities.
 * - User submits their encrypted university code.
 * - Contract checks membership in the encrypted whitelist using FHE.
 * - Only the final eligibility flag is made publicly decryptable.
 * - The user's university code stays encrypted and can only be decrypted
 *   privately by the user via userDecrypt (Relayer SDK).
 *
 * Design notes:
 * - Uses Zama FHEVM official Solidity library.
 * - No FHE operations inside view functions (views only expose handles).
 * - Uses FHE.fromExternal / FHE.allowThis / FHE.allow / FHE.makePubliclyDecryptable.
 * - Only the eEligible flag becomes publicly decryptable; university codes remain private.
 */

import {
  FHE,
  ebool,
  euint16,
  externalEuint16
} from "@fhevm/solidity/lib/FHE.sol";

import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract StudentStatusBenefitFHE is ZamaEthereumConfig {
  // ---------- Ownership ----------
  address public owner;

  modifier onlyOwner() {
    require(msg.sender == owner, "Not owner");
    _;
  }

  constructor() {
    owner = msg.sender;
  }

  function transferOwnership(address newOwner) external onlyOwner {
    require(newOwner != address(0), "zero owner");
    owner = newOwner;
  }

  // ---------- Simple reentrancy guard ----------
  uint256 private _locked = 1;

  modifier nonReentrant() {
    require(_locked == 1, "reentrancy");
    _locked = 2;
    _;
    _locked = 1;
  }

  // ---------- Encrypted student policy ----------
  //
  // University IDs are encoded as uint16 codes by some off-chain registry.
  // The admin can configure up to 3 allowed universities:
  //
  //   eligible := (uniCode == uni1) OR (uniCode == uni2) OR (uniCode == uni3)
  //
  // A slot can be disabled by using code 0 in the off-chain encoding (policy side).
  // All values are stored encrypted and never publicly decrypted.

  euint16 private eUni1;
  euint16 private eUni2;
  euint16 private eUni3;

  bool public policyInitialized;

  event StudentPolicyUpdated(bytes32 uni1Handle, bytes32 uni2Handle, bytes32 uni3Handle);

  /**
   * Admin sets the encrypted university whitelist.
   *
   * All three arguments should be external encrypted uint16 values produced
   * with the Relayer SDK (e.g. createEncryptedInput + add16()).
   *
   * `proof` is the attestation bundle proving the handles belong to this contract.
   */
  function setStudentPolicy(
    externalEuint16 _uni1,
    externalEuint16 _uni2,
    externalEuint16 _uni3,
    bytes calldata  proof
  ) external onlyOwner {
    // Import encrypted university codes from external handles
    eUni1 = FHE.fromExternal(_uni1, proof);
    eUni2 = FHE.fromExternal(_uni2, proof);
    eUni3 = FHE.fromExternal(_uni3, proof);

    // Allow this contract to keep using these ciphertexts later
    FHE.allowThis(eUni1);
    FHE.allowThis(eUni2);
    FHE.allowThis(eUni3);

    policyInitialized = true;

    emit StudentPolicyUpdated(
      FHE.toBytes32(eUni1),
      FHE.toBytes32(eUni2),
      FHE.toBytes32(eUni3)
    );
  }

  // ---------- Applications ----------
  struct StudentApplication {
    address user;

    // Encrypted university code (kept private)
    euint16 eUniversityCode;

    // Encrypted eligibility flag (publicly decryptable)
    ebool   eEligible;

    bool    decided;
  }

  mapping(address => StudentApplication) private apps;

  event StudentChecked(
    address indexed user,
    bytes32 universityHandle,
    bytes32 eligibilityHandle
  );

  /**
   * User submits their encrypted university code.
   *
   * Off-chain:
   *  - Use Relayer SDK to encrypt the university ID as a uint16.
   *  - Get external handle + proof.
   *
   * On-chain:
   *  - Contract imports the ciphertext and compares it to the
   *    encrypted whitelist {eUni1, eUni2, eUni3}.
   *  - Only the resulting boolean eEligible is made publicly decryptable.
   */
  function submitStudentStatus(
    externalEuint16 encUniversityCode,
    bytes calldata  proof
  ) external nonReentrant {
    require(policyInitialized, "Policy not set");

    StudentApplication storage A = apps[msg.sender];

    // 1. Import encrypted university code from external handle
    euint16 eCode = FHE.fromExternal(encUniversityCode, proof);

    // 2. Allow contract + user access
    FHE.allowThis(eCode);
    FHE.allow(eCode, msg.sender);

    // 3. Evaluate hidden policy: membership in the encrypted whitelist
    ebool isUni1 = FHE.eq(eCode, eUni1);
    ebool isUni2 = FHE.eq(eCode, eUni2);
    ebool isUni3 = FHE.eq(eCode, eUni3);

    // eligible := isUni1 OR isUni2 OR isUni3
    ebool eligible = FHE.or(FHE.or(isUni1, isUni2), isUni3);

    // 4. Persist encrypted data
    A.user            = msg.sender;
    A.eUniversityCode = eCode;
    A.eEligible       = eligible;
    A.decided         = true;

    // 5. Allow contract to keep using the stored ciphertexts
    FHE.allowThis(A.eUniversityCode);
    FHE.allowThis(A.eEligible);

    // 6. Make ONLY the eligibility flag publicly decryptable
    FHE.makePubliclyDecryptable(A.eEligible);

    emit StudentChecked(
      msg.sender,
      FHE.toBytes32(A.eUniversityCode),
      FHE.toBytes32(A.eEligible)
    );
  }

  // ---------- View helpers (handles only, no FHE ops) ----------

  /**
   * Returns handles for:
   *  - universityCodeHandle: encrypted university ID (private; user can userDecrypt)
   *  - eligibilityHandle: publicly decryptable student flag
   *  - decided: whether this user has been processed
   */
  function getMyHandles()
    external
    view
    returns (bytes32 universityCodeHandle, bytes32 eligibilityHandle, bool decided)
  {
    StudentApplication storage A = apps[msg.sender];
    return (
      FHE.toBytes32(A.eUniversityCode),
      FHE.toBytes32(A.eEligible),
      A.decided
    );
  }

  /**
   * Public lookup of someone else's eligibility handle.
   * Frontend / anyone can call publicDecrypt on this handle to see whether
   * the address is recognized as a student, without ever revealing the university.
   */
  function getEligibilityHandleOf(address who)
    external
    view
    returns (bytes32 eligibilityHandle, bool decided)
  {
    StudentApplication storage A = apps[who];
    return (FHE.toBytes32(A.eEligible), A.decided);
  }

  /**
   * Optional helper: returns the handle of someone else's university code.
   * This handle is still private; only the user address that has been granted
   * access via FHE.allow(...) can decrypt it via userDecrypt.
   */
  function getUniversityHandleOf(address who)
    external
    view
    returns (bytes32 universityCodeHandle, bool decided)
  {
    StudentApplication storage A = apps[who];
    return (FHE.toBytes32(A.eUniversityCode), A.decided);
  }
}
